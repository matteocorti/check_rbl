#!perl
use strict;
use warnings;
use Test::More;
use File::Temp qw(tempfile);
use Capture::Tiny qw(capture);

my $script = './blib/script/check_rbl';
require $script;

my $packet = Net::DNS::Packet->new('test.example');
for my $record ('TXT ignored', 'A 127.0.0.1', 'A 127.0.0.12') {
    $packet->push(answer => Net::DNS::RR->new("test.example. 60 IN $record"));
}

my $zones = server_filters('one=127.0.0.[10;11;12]', 'two=127.0.0.2', 'three');
is(scalar matching_address($packet, $zones->{one}), '127.0.0.12', 'later matching record');
is(scalar matching_address($packet, $zones->{two}), undef, 'other zone ignores both codes');
is(scalar matching_address($packet, $zones->{three}), '127.0.0.1', 'bare zone accepts first A');
is_deeply(server_filters('one=127.0.0.1', 'one=127.0.0.2'),
    {one => {'127.0.0.1' => 1, '127.0.0.2' => 1}}, 'merge repeated zone');
is_deeply(server_filters('one', 'one=127.0.0.2'), {one => undef}, 'bare zone wins');

for my $bad ('', '127.0.0.256', '127.0.0.[2;]', '127.0.0.[;2]', '127.0.0.[1;300]', 'foo') {
    ok(!server_filters("zone=$bad"), "reject invalid filter '$bad'");
}

my ($fh, $path) = tempfile(UNLINK => 1);
print {$fh} "[rbl]\nserver=one=127.0.0.[10;11]\nserver=two=127.0.0.999\n";
close $fh;
my ($out, $err, $status) = capture {
    system $^X, $script, '-U', 'example.org', "--extra-opts=rbl\@$path";
};
is($status >> 8, 3, 'invalid INI filter returns UNKNOWN');
like($out, qr/Invalid RBL server/, 'filter error reported');
# A closed pipe is immediately readable by the plugin's IO::Select loop.
sub FakeResolver::bgsend {
    my ($self, $name) = @_;
    die "Unexpected lookup $name" unless $name =~ /\Aexample\.org\.(one|two)\z/;
    pipe my $read, my $write or die $!;
    close $write;
    return $read;
}
sub FakeResolver::bgread { return $packet; }

open my $config, '>', $path or die $!;
print {$config} "[rbl]\nserver=one=127.0.0.[10;12]\nserver=two=127.0.0.2\n";
close $config;
($out, $err, $status) = capture {
    my $pid = fork();
    die $! unless defined $pid;
    if (!$pid) {
        no warnings qw(redefine once);
        local *main::init_dns_resolver = sub { return bless {}, 'FakeResolver' };
        local @ARGV = ('-U', 'example.org', '-w', 1, '-c', 2, "--extra-opts=rbl\@$path");
        run();
        exit 255;
    }
    waitpid $pid, 0;
    return $?;
};
is($status >> 8, 1, 'only one zone triggers a warning') or diag $out, $err;
like($out, qr/BLACKLISTED on 1 server of 2 .*127\.0\.0\.12/, 'INI filters apply per query');
done_testing();
