#!/usr/bin/perl
use strict;
use warnings;
use FindBin;
use lib $FindBin::Bin;
use IO::Socket::IP;
use Time::HiRes qw(time sleep);
use Test::More;
use SamsungSSIP;

sub reply {
    my ($length, $message, $status, $payload) = @_;
    my $header = pack('C4', 0xa8, $status, $length - 3, $message);
    return $header . $payload . ("\0" x ($length - 4 - length $payload));
}

sub expect_frame {
    my ($socket, $hex) = @_;
    my $expected = pack('H*', $hex);
    my $actual = SamsungSSIP::read_exact($socket, length($expected), time() + 5);
    die "Got " . unpack('H*', $actual) . ", expected $hex\n" unless $actual eq $expected;
}

sub send_fragments {
    my ($socket, $data, $fragment_size) = @_;
    while (length $data) {
        SamsungSSIP::send_frame($socket, substr($data, 0, $fragment_size, ''));
        sleep(0.001);
    }
}

sub run_simulator {
    my ($listener, $invalid) = @_;
    my $socket = $listener->accept() or die "Simulator accept failed: $!\n";
    expect_frame($socket, '1ba81200');
    send_fragments($socket, reply(70, 0x10, 0, 'Samsung Simulator'), 7);
    expect_frame($socket, '1ba81600');
    send_fragments($socket, reply(32, 0, 0, ''), 3);
    expect_frame($socket, '1ba8241330000026c0000036d0020200000000030000024000');
    send_fragments($socket, reply(32, 0, 0, ''), 8);
    expect_frame($socket, '1ba83100');
    send_fragments($socket, reply(32, 0, 0, ''), 8);
    expect_frame($socket, '1ba82800');
    send_fragments($socket, reply(32, 0x20, 0x08, ''), 8);

    my $stride = 1248;
    my $row = 0;
    for my $lines (584, 584, 586) {
        expect_frame($socket, '1ba82800');
        my $block_size = $invalid ? 31 : $stride * $lines + 16;
        my $descriptor = pack('Nnn', $block_size, $lines, $stride);
        send_fragments($socket, reply(32, $row + $lines == 1754 ? 0x81 : 0x80, 0, $descriptor), 5);
        if ($invalid) {
            expect_frame($socket, '1ba80600');
            send_fragments($socket, reply(32, 0, 0, ''), 8);
            last;
        }
        expect_frame($socket, '1ba82900');
        my $data = join '', map { chr($_ % 256) x 1240 . "\xee" x 8 }
            ($row .. $row + $lines - 1);
        $row += $lines;
        send_fragments($socket, $data . "\xdd" x 16, 5033);
    }
    expect_frame($socket, '1ba81700');
    send_fragments($socket, reply(32, 0, 0, ''), 8);
}

for my $invalid (0, 1) {
    my $listener = IO::Socket::IP->new(LocalHost => '127.0.0.1', LocalPort => 0,
        Listen => 1, ReuseAddr => 1) or die "Simulator listen failed: $!\n";
    my $port = $listener->sockport;
    my $pid = fork();
    die "Simulator fork failed: $!\n" unless defined $pid;
    if (!$pid) {
        alarm 15;
        eval { run_simulator($listener, $invalid) };
        if ($@) { warn $@; exit 1 }
        exit 0;
    }
    close $listener;
    my @image = eval { SamsungSSIP::scan_gray('127.0.0.1', $port) };
    my $error = $@;
    waitpid($pid, 0);
    is($?, 0, $invalid ? 'simulator sees abort then release' : 'simulator sees the complete protocol sequence');
    if ($invalid) {
        like($error, qr/Invalid SSIP band dimensions/, 'rejects a short band descriptor');
        next;
    }
    is($error, '', 'reads a fragmented scan while retrying busy status');
    my ($width, $height, $pixels) = @image;
    is_deeply([$width, $height], [1240, 1754], 'reconstructs the expected page dimensions');
    my $expected = join '', map { chr($_ % 256) x 1240 } 0 .. 1753;
    ok(defined($pixels) && $pixels eq $expected, 'matches all pixels and strips row and band padding');
    my $bmp = SamsungSSIP::gray_bmp(@image);
    my $offset = unpack('x10V', $bmp);
    is(substr($bmp, $offset, 1240), substr($expected, -1240), 'encodes BMP rows in bottom-up order');
}
my ($w, $h, $crop) = SamsungSSIP::crop_gray([2, 2, 3, 4], 4, 4, 'abcdefghijklmnop');
is_deeply([$w, $h, $crop], [2, 2, 'fgjk'], 'crops an offset eSCL region at 150 DPI');
eval { SamsungSSIP::crop_gray([6, 6, 3, 2], 4, 4, 'abcdefghijklmnop') };
like($@, qr/Invalid eSCL region/, 'rejects a crop outside the capture');
done_testing();
