package SamsungSSIP;
use strict;
use warnings;
use IO::Select;
use IO::Socket::IP;
use Time::HiRes qw(time sleep);
use File::Temp ();
use File::Spec;

use constant {
    TCP_PORT => 9400,
    WIDTH => 1240,
    HEIGHT => 1754,
    MAX_BLOCK => 1024 * 1024,
    SCAN_SECONDS => 60,
};

sub read_exact {
    my ($socket, $size, $deadline) = @_;
    my $selector = IO::Select->new($socket);
    my $buffer = '';
    while (length($buffer) < $size) {
        my $remaining = $deadline - time();
        die "SSIP read timed out\n" unless $remaining > 0 && $selector->can_read($remaining);
        my $count = sysread($socket, $buffer, $size - length($buffer), length($buffer));
        die "SSIP socket read failed: $!\n" unless defined $count;
        die "SSIP connection closed during reply\n" unless $count;
    }
    return $buffer;
}

sub send_frame {
    my ($socket, $frame) = @_;
    local $SIG{PIPE} = 'IGNORE';
    my $offset = 0;
    while ($offset < length($frame)) {
        my $written = syswrite($socket, $frame, length($frame) - $offset, $offset);
        die "SSIP socket write failed: $!\n" unless $written;
        $offset += $written;
    }
}

sub command {
    my ($socket, $opcode, $deadline, $frame) = @_;
    $frame //= pack('C4', 0x1b, 0xa8, $opcode, 0);
    my $reply_size = $opcode == 0x12 ? 70 : 32;

    while (time() < $deadline) {
        send_frame($socket, $frame);
        my $reply = read_exact($socket, $reply_size, $deadline);
        my ($signature, $status, $length, $message) = unpack('C4', $reply);
        die "Invalid SSIP reply header\n" unless $signature == 0xa8 && $length + 3 == $reply_size;
        return $reply if $status == 0 && ($opcode != 0x28 || $message == 0x80 || $message == 0x81);

        my $status_offset = $opcode == 0x28 && $message != 0x20 ? 12 : 4;
        my $flags = unpack('n', substr($reply, $status_offset, 2));
        if ($status == 0x08 ||
                ($status == 0x02 && ($flags & 0x480) && !($flags & ~0x481)) ||
                ($opcode == 0x28 && $status == 0 && ($message == 0 || $message == 0x20))) {
            sleep(0.1);
            next;
        }
        die sprintf("SSIP command %02x failed: status=%02x message=%02x flags=%04x\n",
            $opcode, $status, $message, $flags);
    }
    die sprintf("SSIP command %02x timed out\n", $opcode);
}

sub scan_gray {
    my ($host, $port) = @_;
    my $socket = IO::Socket::IP->new(PeerHost => $host, PeerPort => $port // TCP_PORT,
        Type => Socket::SOCK_STREAM(), Timeout => 5) or die "SSIP connection to $host failed: $!\n";
    my $deadline = time() + SCAN_SECONDS;
    my ($reserved, $rows, $pixels) = (0, 0, '');
    my $ok = eval {
        my $inquiry = command($socket, 0x12, $deadline);
        die "SSIP reply is not product information\n" unless ord(substr($inquiry, 3, 1)) == 0x10;
        command($socket, 0x16, $deadline);
        $reserved = 1;

        # A4 at 150 DPI, zero offsets, Gray8, uncompressed, flatbed.
        my $window = pack('C5N2C12', 0x1b, 0xa8, 0x24, 0x13, 0x30,
            WIDTH * 8, HEIGHT * 8, 2, 2, 0, 0, 0, 0, 3, 0, 0, 2, 0x40, 0);
        command($socket, 0x24, $deadline, $window);
        command($socket, 0x31, $deadline);

        my $band_stride;
        while (1) {
            my $reply = command($socket, 0x28, $deadline);
            my ($message, $bytes, $lines, $stride) = unpack('x3CNnn', $reply);
            my $discard = ord substr($reply, 14, 1);
            die "Unsupported SSIP discard count: $discard\n" if $discard;
            die "Invalid SSIP band dimensions\n"
                unless $lines > 0 && $rows + $lines <= HEIGHT + 64 &&
                $stride >= WIDTH && $stride <= WIDTH + 64 &&
                $bytes >= $lines * $stride && $bytes <= MAX_BLOCK;
            $band_stride //= $stride;
            die "SSIP band stride changed during scan\n" if $stride != $band_stride;

            send_frame($socket, pack('C4', 0x1b, 0xa8, 0x29, 0));
            my $band = read_exact($socket, $bytes, $deadline);
            for my $line (0 .. $lines - 1) {
                last if $rows + $line >= HEIGHT;
                $pixels .= substr($band, $line * $stride, WIDTH);
            }
            $rows += $lines;
            last if $message == 0x81;
        }
        die "SSIP scan ended before the requested height ($rows rows)\n" if $rows < HEIGHT;
        1;
    };
    my $error = $@;

    if ($reserved) {
        eval { command($socket, 0x06, time() + 1) } unless $ok;
        my $released = eval { command($socket, 0x17, time() + 2); 1 };
        warn "SSIP release failed: $@" unless $released;
    }
    close $socket;
    die $error unless $ok;
    return (WIDTH, HEIGHT, $pixels);
}

sub gray_bmp {
    my ($width, $height, $pixels) = @_;
    my $row_size = ($width + 3) & ~3;
    my $palette = join '', map { pack('C4', $_, $_, $_, 0) } 0 .. 255;
    my $offset = 14 + 40 + length $palette;
    my $bitmap_size = $row_size * $height;
    my $file_header = pack('a2VvvV', 'BM', $offset + $bitmap_size, 0, 0, $offset);
    my $image_header = pack('VVVvvVVVVVV', 40, $width, $height, 1, 8, 0,
        $bitmap_size, 5906, 5906, 256, 0);
    my $padding = "\0" x ($row_size - $width);
    my $rows = join '', map { substr($pixels, $_ * $width, $width) . $padding } reverse 0 .. $height - 1;
    return $file_header . $image_header . $palette . $rows;
}

# eSCL coordinates are in 1/300 inch; the full SSIP capture is 150 DPI.
sub crop_gray {
    my ($region, $width, $height, $pixels) = @_;
    my ($x, $y, $w, $h) = @$region;
    die "Invalid eSCL region\n" unless $w > 0 && $h > 0 &&
        $x >= 0 && $y >= 0 && $x + $w <= 2 * $width && $y + $h <= 2 * $height;
    my ($left, $top) = (int($x / 2), int($y / 2));
    my ($columns, $rows) = (int(($x + $w + 1) / 2) - $left,
        int(($y + $h + 1) / 2) - $top);
    my $crop = join '', map { substr($pixels, ($_ + $top) * $width + $left, $columns) }
        0 .. $rows - 1;
    return ($columns, $rows, $crop);
}

sub scan_jpeg {
    my ($host, $region) = @_;
    my $dir = File::Temp->newdir;
    my $bmp = File::Spec->catfile($dir, 'scan.bmp');
    my $jpg = File::Spec->catfile($dir, 'scan.jpg');
    my ($width, $height, $pixels) = crop_gray($region, scan_gray($host));
    my $bitmap = gray_bmp($width, $height, $pixels);
    open my $output, '>:raw', $bmp or die "Cannot open temporary bitmap: $!\n";
    print {$output} $bitmap or die "Cannot write temporary bitmap: $!\n";
    close $output or die "Cannot close temporary bitmap: $!\n";
    system('/usr/bin/sips', '-s', 'format', 'jpeg', $bmp, '--out', $jpg) == 0
        or die "sips JPEG conversion failed\n";
    open my $input, '<:raw', $jpg or die "Cannot read converted JPEG: $!\n";
    my $jpeg = do { local $/; <$input> };
    die "Invalid JPEG from sips\n" unless defined($jpeg) && substr($jpeg, 0, 2) eq "\xff\xd8";
    print "SSIP scan rendered: ${width}x${height}, " . length($jpeg) . " JPEG bytes\n";
    if ($ENV{ESCL_DEBUG_JPEG}) {
        my ($debug, $path) = File::Temp::tempfile('escl-preview-XXXXXX',
            SUFFIX => '.jpg', DIR => File::Spec->curdir);
        binmode $debug;
        print {$debug} $jpeg or die "Cannot write debug JPEG: $!\n";
        close $debug or die "Cannot close debug JPEG: $!\n";
        print "Saved eSCL image: $path\n";
    }
    return $jpeg;
}

1;
