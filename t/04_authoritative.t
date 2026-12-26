#!perl
use strict;
use warnings;
use Test::More;
use English qw(-no_match_vars);
use Carp qw(croak);
use POSIX qw(WEXITSTATUS);
use Readonly;
our $VERSION = '1.0.0';
Readonly my $UNKNOWN => 3;
use Capture::Tiny qw(capture);
my $script = './blib/script/check_rbl';
require $script;

# Exercise real resolver configuration and IO::Select without network access.
my ( $case, %replies );

sub host_records {
    my ( $packet, $name, $type ) = @_;
    my @data;
    if ( $name eq 'mail.test' ) {
        return $type eq 'A' ? '192.0.2.10' : '2001:db8::1';
    }
    if ( $name eq 'ipv6.test' ) {
        $packet->push(
            answer => Net::DNS::RR->new('ipv6.test. 60 IN CNAME target.test.')
        );
        if ( $type eq 'AAAA' ) {
            $packet->push( answer =>
                  Net::DNS::RR->new('target.test. 60 IN AAAA 2001:db8::1') );
        }
    }
    elsif ( $name eq 'error.test' ) {
        $packet->header->rcode('SERVFAIL');
    }
    elsif ( $name =~ /[.]one[.]test$/mxs ) {
        @data = qw(127.255.255.254);
    }
    return @data;
}

sub direct_records {
    my ($packet) = @_;
    my @data;
    if ( $case ne 'referral' ) { $packet->header->aa(1); }
    if ( $case eq 'negative' ) {
        $packet->header->rcode('NXDOMAIN');
    }
    elsif ( $case eq 'empty' ) {
        @data = ();
    }
    elsif ( $case eq 'failure' ) {
        $packet->header->rcode('SERVFAIL');
    }
    else {
        @data =
          $case eq 'blocked'
          ? ('127.255.255.254')
          : qw(127.0.0.1 127.0.0.12);
    }
    return @data;
}

sub Net::DNS::Resolver::bgsend {
    my ( $res, $name, $type ) = @_;
    my $mode    = $res->recurse ? 'recursive' : 'direct';
    my @servers = $res->nameservers;
    print "QUERY $mode $type $name via @servers\n" or croak $OS_ERROR;
    my $packet = Net::DNS::Packet->new( $name, $type );
    my @data;
    if ( $mode eq 'direct' ) {
        @data = direct_records($packet);
    }
    elsif ( $type eq 'NS' ) {
        if ( $case eq 'parent' && $name eq 'sub.one.test' ) {
            $packet->push(
                authority => Net::DNS::RR->new(
'one.test. 60 IN SOA ns.one.test. admin.one.test. 1 60 60 60 60'
                )
            );
        }
        elsif ( $case ne 'missing' ) {
            @data = ("ns.$name.");
        }
    }
    elsif ( $name =~ /^ns[.]/mxs ) {
        @data =
            $type eq 'AAAA'        ? ('2001:db8::1')
          : $name eq 'ns.one.test' ? ('192.0.2.1')
          :                          ('192.0.2.2');
    }
    else { @data = host_records( $packet, $name, $type ); }
    for my $value (@data) {
        $packet->push(
            answer => Net::DNS::RR->new("$name. 60 IN $type $value") );
    }
    pipe my $read, my $write or croak $OS_ERROR;
    close $write or croak $OS_ERROR;
    $replies{$read} = [ $res, $packet ];
    return $read;
}

# Replace only the inherited network methods in this test process.

sub Net::DNS::Resolver::bgread {
    my ( $res, $sock ) = @_;
    my $reply = delete $replies{$sock};
    if ( $reply->[0] != $res ) { croak 'Wrong resolver'; }
    return $reply->[1];
}

sub run_case {
    my ( $scenario, $expected, @args )   = @_;
    my ( $out,      $err,      $status ) = capture {
        my $pid = fork;
        if ( !defined $pid ) { croak $OS_ERROR; }
        if ( !$pid ) {
            $case = $scenario;
            local @ARGV = ( '-w', 1, '-c', 2, '--workers', 1, @args );
            run();
            croak 'Expected plugin to exit';
        }
        waitpid $pid, 0;
        return $CHILD_ERROR;
    };
    is( WEXITSTATUS($status), $expected, "$scenario exit status" )
      or diag $out, $err;
    return $out;
}

my @base = ( '-U', 'example.org', '-s', 'one.test' );
my $out  = run_case( 'default', 1, @base );
unlike( $out, qr/QUERY[ ].*[ ]NS[ ]/mxs, 'fallback off by default' );
$out =
  run_case( 'automatic', 1, '-U', 'example.org', '-s',
    'one.test=127.0.0.[10;12]',
    '-s', 'two.test', '--authoritative-fallback', '-n', '192.0.2.9' );
ok( index( $out, 'recursive NS one.test via 192.0.2.9' ) >= 0,
    'custom resolver discovers NS' );
ok( index( $out, 'NS two.test' ) < 0, 'unblocked zone left alone' );
ok( index( $out, 'direct A example.org.one.test via 192.0.2.1' ) >= 0,
    'retry blocked zone directly' );
like(
    $out,
    qr/BLACKLISTED[ ]on[ ]1[ ]server[ ]of[ ]2[ ].*127[.]0[.]0[.]12/mxs,
    'filter after retry'
);
$out = run_case( 'always', 2, '-A', '-H', 'mail.test', '-s', 'one.test',
    '-s', 'two.test', '--force-ipv4-resolver', '--workers', 2 );
ok( index( $out, 'recursive A mail.test' ) >= 0, 'normal host resolution' );
ok( index( $out, 'direct A 10.2.0.192.one.test via 192.0.2.1' ) >= 0,
    'first zone' );
ok( index( $out, 'direct A 10.2.0.192.two.test via 192.0.2.2' ) >= 0,
    'second zone' );
unlike(
    $out,
    qr/AAAA|recursive[ ]A[ ]10[.]/mxs,
    'IPv4 only and no recursive RBL query'
);
run_case( 'negative', 0, @base, '-A' );
run_case( 'empty',    0, @base, '--authoritative-fallback' );
run_case( 'filtered', 0, '-U', 'example.org', '-s', 'one.test=127.0.0.5',
    '-A' );
run_case( 'whitelist', 0, @base, '-A', '--whitelistings' );
run_case( 'conflict', $UNKNOWN, @base, '-A', '-n', '192.0.2.9' );

for my $error (qw(missing failure referral blocked)) {
    $out = run_case( $error, $UNKNOWN, @base, '--authoritative-fallback' );
    ok( index( $out, 'BLACKLISTED' ) < 0, "$error does not produce a listing" );
}
$out = run_case( 'parent', 1, '-U', 'example.org', '-A', '-s', 'sub.one.test' );
ok(
    index( $out, 'recursive NS one.test' ) >= 0,
    'look up enclosing zone from SOA'
);
ok( index( $out, 'direct A example.org.sub.one.test via 192.0.2.1' ) >= 0,
    'query original RBL name at parent authority' );

# Host address selection is separate from RBL queries and DNS transport.
my @host = ( '-s', 'one.test=127.255.255.254', '-H' );
Readonly my $ZERO_NIBBLES => 23;
my $reverse = '1.' . ( '0.' x $ZERO_NIBBLES ) . '8.b.d.0.1.0.0.2.one.test';
$out = run_case( 'IPv6 fallback', 1, @host, 'ipv6.test.' );
my $first_query    = index $out, 'QUERY recursive A ipv6.test ';
my $fallback_query = index $out, 'QUERY recursive AAAA ipv6.test ';
ok( $first_query >= 0 && $fallback_query > $first_query,
    'try A then AAAA through CNAME' );
like(
    $out,
    qr/recursive[ ]A[ ]\Q$reverse\E[ ]/mxs,
    'IPv6 nibbles reversed for RBL A query'
);
$out = run_case( 'dual stack', 1, @host, 'mail.test' );
ok( index( $out, 'recursive A 10.2.0.192.one.test' ) >= 0, 'prefer IPv4' );
ok( index( $out, 'AAAA' ) < 0, 'no extra query after A success' );

for my $flag (qw(-6 --ipv6)) {
    $out =
      run_case( $flag, 1, @host, 'mail.test', $flag, '--force-ipv4-resolver' );
    ok( index( $out, 'recursive A mail.test' ) < 0, 'skip target A lookup' );
    like(
        $out,
        qr/recursive[ ]A[ ]\Q$reverse\E[ ]/mxs,
        'IPv6 target with IPv4 resolver'
    );
}
for my $flag (qw(-4 --ipv4)) {
    $out = run_case( $flag, $UNKNOWN, @host, 'ipv6.test', $flag );
    ok( index( $out, 'AAAA' ) < 0, 'IPv4 only disables fallback' );
}
run_case( 'conflicting flags',  $UNKNOWN, @host, 'mail.test',   '-4', '-6' );
run_case( 'wrong IPv6 literal', $UNKNOWN, @host, '2001:db8::1', '-4' );
run_case( 'wrong IPv4 literal', $UNKNOWN, @host, '192.0.2.10',  '-6' );
run_case( 'no addresses',       $UNKNOWN, @host, 'empty.test' );
$out = run_case( 'DNS error', $UNKNOWN, @host, 'error.test' );
ok( index( $out, 'AAAA' ) < 0, 'SERVFAIL does not imply missing A records' );
done_testing();
