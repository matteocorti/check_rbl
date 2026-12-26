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
use File::Temp qw(tempfile);
use Capture::Tiny qw(capture);

my $script = './blib/script/check_rbl';
require $script;

my $packet = Net::DNS::Packet->new('test.example');
for my $record ( 'TXT ignored', 'A 127.0.0.1', 'A 127.0.0.12' ) {
    $packet->push( answer => Net::DNS::RR->new("test.example. 60 IN $record") );
}

my $zones =
  server_filters( 'one=127.0.0.[10;11;12]', 'two=127.0.0.2', 'three' );
is( scalar matching_address( $packet, $zones->{one} ),
    '127.0.0.12', 'later matching record' );
is( scalar matching_address( $packet, $zones->{two} ),
    undef, 'other zone ignores both codes' );
is( scalar matching_address( $packet, $zones->{three} ),
    '127.0.0.1', 'bare zone accepts first A' );
is_deeply(
    server_filters( 'one=127.0.0.1', 'one=127.0.0.2' ),
    { one => { '127.0.0.1' => 1, '127.0.0.2' => 1 } },
    'merge repeated zone'
);
is_deeply(
    server_filters( 'one', 'one=127.0.0.2' ),
    { one => undef },
    'bare zone wins'
);

for my $bad (
    q{}, '127.0.0.256', '127.0.0.[2;]', '127.0.0.[;2]',
    '127.0.0.[1;300]', 'foo'
  )
{
    ok( !server_filters("zone=$bad"), "reject invalid filter '$bad'" );
}

my ( $fh, $path ) = tempfile( UNLINK => 1 );
print {$fh} "[rbl]\nserver=one=127.0.0.[10;11]\nserver=two=127.0.0.999\n"
  or croak $OS_ERROR;
close $fh or croak $OS_ERROR;
my ( $out, $err, $status ) = capture {
    system $EXECUTABLE_NAME, $script, '-U', 'example.org',
      "--extra-opts=rbl\@$path";
};
is( WEXITSTATUS($status), $UNKNOWN, 'invalid INI filter returns UNKNOWN' );
ok( index( $out, 'Invalid RBL server' ) >= 0, 'filter error reported' );

# A closed pipe is immediately readable by the plugin's IO::Select loop.
sub Net::DNS::Resolver::bgsend {
    my ( $self, $name ) = @_;
    if ( $name !~ /\Aexample[.]org[.](?:one|two)\z/mxs ) {
        croak "Unexpected lookup $name";
    }
    pipe my $read, my $write or croak $OS_ERROR;
    close $write or croak $OS_ERROR;
    return $read;
}
sub Net::DNS::Resolver::bgread { return $packet; }

open my $config, '>', $path or croak $OS_ERROR;
print {$config} "[rbl]\nserver=one=127.0.0.[10;12]\nserver=two=127.0.0.2\n"
  or croak $OS_ERROR;
close $config or croak $OS_ERROR;
( $out, $err, $status ) = capture {
    my $pid = fork;
    if ( !defined $pid ) { croak $OS_ERROR; }
    if ( !$pid ) {
        local @ARGV =
          ( '-U', 'example.org', '-w', 1, '-c', 2, "--extra-opts=rbl\@$path" );
        run();
        croak 'Expected plugin to exit';
    }
    waitpid $pid, 0;
    return $CHILD_ERROR;
};
is( WEXITSTATUS($status), 1, 'only one zone triggers a warning' )
  or diag $out, $err;
like(
    $out,
    qr/BLACKLISTED[ ]on[ ]1[ ]server[ ]of[ ]2[ ].*127[.]0[.]0[.]12/mxs,
    'INI filters apply per query'
);
done_testing();
