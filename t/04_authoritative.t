#!perl
use strict;
use warnings;
use Test::More;
use Capture::Tiny qw(capture);
my $script = './blib/script/check_rbl';
require $script;

# Exercise real resolver configuration and IO::Select without network access.
my ( $case, %replies );
sub Net::DNS::Resolver::bgsend {
    my ( $res, $name, $type ) = @_;
    my $mode = $res->recurse ? 'recursive' : 'direct';
    my @servers = $res->nameservers;
    print "QUERY $mode $type $name via @servers\n";
    my $packet = Net::DNS::Packet->new( $name, $type );
    my @data;
    if ( $mode eq 'direct' ) {
        $packet->header->aa(1) unless $case eq 'referral';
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
            @data = $case eq 'blocked' ? ('127.255.255.254') : qw(127.0.0.1 127.0.0.12);
        }
    }
    elsif ( $type eq 'NS' ) {
        if ( $case eq 'parent' && $name eq 'sub.one.test' ) {
            $packet->push( authority => Net::DNS::RR->new(
                'one.test. 60 IN SOA ns.one.test. admin.one.test. 1 60 60 60 60' ) );
        }
        else {
            @data = ("ns.$name.") unless $case eq 'missing';
        }
    }
    elsif ( $name =~ /^ns[.]/ ) {
        @data = $type eq 'AAAA' ? ('2001:db8::1')
          : $name eq 'ns.one.test' ? ('192.0.2.1') : ('192.0.2.2');
    }
    elsif ( $name eq 'mail.test' ) {
        @data = $type eq 'A' ? ('192.0.2.10') : ('2001:db8::1');
    }
    elsif ( $name eq 'ipv6.test' ) {
        $packet->push( answer => Net::DNS::RR->new(
            'ipv6.test. 60 IN CNAME target.test.' ) );
        if ( $type eq 'AAAA' ) {
            $packet->push( answer => Net::DNS::RR->new(
                'target.test. 60 IN AAAA 2001:db8::1' ) );
        }
    }
    elsif ( $name eq 'error.test' ) {
        $packet->header->rcode('SERVFAIL');
    }
    elsif ( $name =~ /[.]one[.]test$/ ) {
        @data = qw(127.255.255.254);
    }
    for my $value (@data) {
        $packet->push( answer => Net::DNS::RR->new("$name. 60 IN $type $value") );
    }
    pipe my $read, my $write or die $!;
    close $write;
    $replies{$read} = [ $res, $packet ];
    return $read;
}

# Replace only the inherited network methods in this test process.

sub Net::DNS::Resolver::bgread {
    my ( $res, $sock ) = @_;
    my $reply = delete $replies{$sock};
    die 'Wrong resolver' unless $reply->[0] == $res;
    return $reply->[1];
}

sub run_case {
    my ( $scenario, $expected, @args ) = @_;
    my ( $out, $err, $status ) = capture {
        my $pid = fork();
        die $! unless defined $pid;
        if ( !$pid ) {
            $case = $scenario;
            local @ARGV = ( '-w', 1, '-c', 2, '--workers', 1, @args );
            run();
            exit 255;
        }
        waitpid $pid, 0;
        return $?;
    };
    is( $status >> 8, $expected, "$scenario exit status" ) or diag $out, $err;
    return $out;
}

my @base = ( '-U', 'example.org', '-s', 'one.test' );
my $out = run_case( 'default', 1, @base );
unlike( $out, qr/QUERY .* NS /, 'fallback off by default' );
$out = run_case( 'automatic', 1, '-U', 'example.org', '-s', 'one.test=127.0.0.[10;12]',
    '-s', 'two.test', '--authoritative-fallback', '-n', '192.0.2.9' );
like( $out, qr/recursive NS one.test via 192.0.2.9/, 'custom resolver discovers NS' );
unlike( $out, qr/NS two.test/, 'unblocked zone left alone' );
like( $out, qr/direct A example.org.one.test via 192.0.2.1/, 'retry blocked zone directly' );
like( $out, qr/BLACKLISTED on 1 server of 2 .*127\.0\.0\.12/, 'filter after retry' );
$out = run_case( 'always', 2, '-A', '-H', 'mail.test', '-s', 'one.test',
    '-s', 'two.test', '--force-ipv4-resolver', '--workers', 2 );
like( $out, qr/recursive A mail.test/, 'normal host resolution' );
like( $out, qr/direct A 10.2.0.192.one.test via 192.0.2.1/, 'first zone' );
like( $out, qr/direct A 10.2.0.192.two.test via 192.0.2.2/, 'second zone' );
unlike( $out, qr/AAAA|recursive A 10[.]/, 'IPv4 only and no recursive RBL query' );
run_case( 'negative', 0, @base, '-A' );
run_case( 'empty', 0, @base, '--authoritative-fallback' );
run_case( 'filtered', 0, '-U', 'example.org', '-s', 'one.test=127.0.0.5', '-A' );
run_case( 'whitelist', 0, @base, '-A', '--whitelistings' );
run_case( 'conflict', 3, @base, '-A', '-n', '192.0.2.9' );
for my $error (qw(missing failure referral blocked)) {
    $out = run_case( $error, 3, @base, '--authoritative-fallback' );
    unlike( $out, qr/BLACKLISTED/, "$error does not produce a listing" );
}
$out = run_case( 'parent', 1, '-U', 'example.org', '-A', '-s', 'sub.one.test' );
like( $out, qr/recursive NS one[.]test/, 'look up enclosing zone from SOA' );
like( $out, qr/direct A example[.]org[.]sub[.]one[.]test via 192[.]0[.]2[.]1/,
    'query original RBL name at parent authority' );
# Host address selection is separate from RBL queries and DNS transport.
my @host = ( '-s', 'one.test=127.255.255.254', '-H' );
my $reverse = '1.' . ( '0.' x 23 ) . '8.b.d.0.1.0.0.2.one.test';
$out = run_case( 'IPv6 fallback', 1, @host, 'ipv6.test.' );
like( $out, qr/recursive A ipv6\.test .*\nQUERY recursive AAAA ipv6\.test /,
    'try A then AAAA through CNAME' );
like( $out, qr/recursive A \Q$reverse\E /, 'IPv6 nibbles reversed for RBL A query' );
$out = run_case( 'dual stack', 1, @host, 'mail.test' );
like( $out, qr/recursive A 10\.2\.0\.192\.one\.test/, 'prefer IPv4' );
unlike( $out, qr/AAAA/, 'no extra query after A success' );
for my $flag (qw(-6 --ipv6)) {
    $out = run_case( $flag, 1, @host, 'mail.test', $flag, '--force-ipv4-resolver' );
    unlike( $out, qr/recursive A mail\.test/, 'skip target A lookup' );
    like( $out, qr/recursive A \Q$reverse\E /, 'IPv6 target with IPv4 resolver' );
}
for my $flag (qw(-4 --ipv4)) {
    $out = run_case( $flag, 3, @host, 'ipv6.test', $flag );
    unlike( $out, qr/AAAA/, 'IPv4 only disables fallback' );
}
run_case( 'conflicting flags', 3, @host, 'mail.test', '-4', '-6' );
run_case( 'wrong IPv6 literal', 3, @host, '2001:db8::1', '-4' );
run_case( 'wrong IPv4 literal', 3, @host, '192.0.2.10', '-6' );
run_case( 'no addresses', 3, @host, 'empty.test' );
$out = run_case( 'DNS error', 3, @host, 'error.test' );
unlike( $out, qr/AAAA/, 'SERVFAIL does not imply missing A records' );
done_testing();
