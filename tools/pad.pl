#!/usr/bin/perl
# AIショートカットパッド 設定の道具（Mac 版）。Windows 版 pad.ps1 と同じ使い方（taskbar は Windows だけ）。
# Mac に最初から入っている Perl だけで動く。通信の部分は AI通知ランプの lamp.pl（Mac で動作確認済み）と同じ。
# （試験中: Mac の実機ではまだ動かしていない）
#
#   perl pad.pl find                    パッドを探して、見つかった通信口とファームの版を表示
#   perl pad.pl send "<合図>" ["<合図>" ...]   合図を順に送り、返事を表示
#   perl pad.pl test [秒]               ボタンの試験（試験中だけ F13〜F15 にして、終わったら元に戻す。既定 60 秒）
#
# 結果の行の先頭: OK＝成功 / NG＝失敗（そのあとに理由）/ >＝送った合図 / （2 文字下げ）＝パッドの返事
# パッドは /dev/cu.usbmodem* として見える。「ID?」に「AIPAD」と答えたものだけをパッドとみなす。
use strict;
use warnings;
use utf8;
use Time::HiRes qw(time sleep);
use Fcntl qw(:DEFAULT);
use POSIX qw(:termios_h strftime);
binmode(STDOUT, ':encoding(UTF-8)');

my $LastErr = '';

sub open_port {
    my ($port) = @_;
    my $fh;
    unless (sysopen($fh, $port, O_RDWR | O_NOCTTY | O_NONBLOCK)) {
        $LastErr = $!{EBUSY} ? 'ほかのソフトがこの口を使っています' : ($!{EACCES} || $!{EPERM}) ? 'この口を開く許可がありません' : "口を開けませんでした（$!）";
        return undef;
    }
    my $fd = fileno($fh);
    my $t = POSIX::Termios->new;
    unless ($t->getattr($fd)) { close $fh; $LastErr = '口の設定を読めませんでした'; return undef; }
    $t->setiflag(0); $t->setoflag(0); $t->setlflag(0);
    $t->setcflag(CS8 | CREAD | CLOCAL);
    my $baud = eval { POSIX::B115200() } // 115200;
    eval { $t->setispeed($baud); $t->setospeed($baud); };
    $t->setcc(VMIN, 0); $t->setcc(VTIME, 0);
    $t->setattr($fd, TCSANOW);
    # CH552 は DTR が無いと返事しない（TIOCMBIS = 0x8004746c、DTR|RTS = 0x006）
    eval { my $bits = pack('i', 0x006); ioctl($fh, 0x8004746c, $bits); };
    sleep(0.3);
    my $junk; 1 while (sysread($fh, $junk, 256) // 0) > 0;
    return $fh;
}

# 改行までの 1 行を読む。timeout 秒たっても来なければ undef
sub read_line {
    my ($fh, $bufref, $timeout) = @_;
    my $end = time + $timeout;
    while (1) {
        if ($$bufref =~ s/^(.*?)\r?\n//) { return $1; }
        my $left = $end - time;
        return undef if $left <= 0;
        my $rin = '';
        vec($rin, fileno($fh), 1) = 1;
        my $n = select(my $rout = $rin, undef, undef, $left);
        if ($n && $n > 0) {
            my $chunk;
            my $r = sysread($fh, $chunk, 256);
            if (defined $r && $r > 0) { $$bufref .= $chunk; }
            elsif (defined $r && $r == 0) { return undef; }
            elsif (!$!{EAGAIN} && !$!{EINTR}) { return undef; }
        }
    }
}

# 合図を 1 つ送り、返事の行を返す（0.4 秒なにも来なければ終わり）
sub send_line {
    my ($fh, $bufref, $line) = @_;
    syswrite($fh, "$line\n");
    my @r;
    my $end = time + 5;
    while (time < $end) {
        my $l = read_line($fh, $bufref, 0.4);
        last unless defined $l;
        $l =~ s/\s+$//;
        push @r, $l;
    }
    return @r;
}

# パッドを探して開く（見つからなければ理由を表示して終わる）
sub open_pad {
    my @found;
    for my $port (glob('/dev/cu.usbmodem*')) {
        my $fh = open_port($port) or next;
        my $buf = '';
        my @r = send_line($fh, \$buf, 'ID?');
        if (@r && $r[0] =~ /^AIPAD/) { push @found, [$port, $fh, $r[0]]; }
        else { close $fh; }
    }
    if (!@found) {
        print "NG パッドが見つかりません。USB ケーブルで Mac に直接挿してあるか確かめてください（USB ハブは使わない）。『アクセサリの接続を許可しますか？』と出たら『許可』を押してください。挿し直して 5 秒待ってから、もう一度 find を実行してください。", ($LastErr ? "（$LastErr）" : ''), "\n";
        exit 1;
    }
    if (@found > 1) {
        print "NG パッドが " . scalar(@found) . " 台つながっています（" . join(', ', map { $_->[0] } @found) . "）。設定する 1 台だけを挿してください。\n";
        exit 1;
    }
    return @{ $found[0] };
}

my $cmd = lc(shift(@ARGV) // 'find');

if ($cmd eq 'find') {
    my ($port, $fh, $id) = open_pad();
    print "OK パッドが見つかりました: $port（$id）\n";
    close $fh;
}
elsif ($cmd eq 'send') {
    if (!@ARGV) { print "NG 送る合図がありません。例: perl pad.pl send \"GET\"\n"; exit 1; }
    my ($port, $fh) = open_pad();
    my $buf = '';
    my $bad = 0;
    for my $line (@ARGV) {
        print "> $line\n";
        my @r = send_line($fh, \$buf, $line);
        print "  $_\n" for @r;
        $bad = 1 if grep { $_ eq 'ERR' } @r;
    }
    close $fh;
    if ($bad) { print "NG 受け付けられなかった合図があります（ERR）。書き方を README の「合図の書き方」で確かめてください。\n"; exit 1; }
    print "OK\n";
}
elsif ($cmd eq 'test') {
    my $sec = shift(@ARGV) // 60;
    $sec = 60 unless $sec =~ /^\d+$/;
    $sec = 5 if $sec < 5;
    $sec = 300 if $sec > 300;
    my ($port, $fh) = open_pad();
    my $buf = '';
    my @saved = grep { /^KEY[1-3] / } send_line($fh, \$buf, 'GET');
    if (@saved != 3) { print "NG 今の設定を読めませんでした。試験はしていません。\n"; exit 1; }
    my $restore = sub {
        my $ok = 1;
        for my $k (@saved) {
            (my $c = $k) =~ s/^KEY([1-3]) /SET $1 /;
            my @r = send_line($fh, \$buf, $c);
            unless (grep { $_ eq 'OK' } @r) { $ok = 0; print "NG 元に戻せませんでした: $c\n"; }
        }
        print "OK 元の設定に戻しました。\n" if $ok;
    };
    local $SIG{INT} = sub { $restore->(); exit 1; };
    for my $c ('SET 1 00 68', 'SET 2 00 69', 'SET 3 00 6A') {
        my @r = send_line($fh, \$buf, $c);
        unless (grep { $_ eq 'OK' } @r) { print "NG 試験用のキーにできませんでした（$c）。\n"; $restore->(); exit 1; }
    }
    print "OK 試験を始めました（$sec 秒）。ボタンを押すと、下に番号が出ます。試験中は押しても画面には何も起きません。\n";
    my %pressed;
    my $end = time + $sec;
    while (time < $end && keys(%pressed) < 3) {
        my $l = read_line($fh, \$buf, 0.3);
        next unless defined $l;
        if ($l =~ /^PRESS ([1-3])/) { $pressed{$1} = 1; print '  ' . strftime('%H:%M:%S', localtime) . " ボタン$1 が押されました\n"; }
    }
    print '結果: ' . join('、', map { $pressed{$_} ? "ボタン$_=OK" : "ボタン$_=届かず" } 1 .. 3) . "\n";
    $restore->();
    close $fh;
}
elsif ($cmd eq 'taskbar') {
    print "NG taskbar は Windows だけの機能です。Mac では、アプリを開くショートカットを決めてから割り当ててください（README の Mac の項）。\n";
    exit 1;
}
else {
    print "NG 知らない使い方です: $cmd（find / send / test）\n";
    exit 1;
}
