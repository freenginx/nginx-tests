#!/usr/bin/perl

# (C) Maxim Dounin

# Tests for mail limit_conn.

###############################################################################

use warnings;
use strict;

use Test::More;
use MIME::Base64;
use Socket qw/ CRLF /;

BEGIN { use FindBin; chdir($FindBin::Bin); }

use lib 'lib';
use Test::Nginx;
use Test::Nginx::IMAP;
use Test::Nginx::POP3;
use Test::Nginx::SMTP;

###############################################################################

select STDERR; $| = 1;
select STDOUT; $| = 1;

local $SIG{PIPE} = 'IGNORE';

my $t = Test::Nginx->new()
	->has(qw/mail imap pop3 smtp http map rewrite/)->plan(6)
	->write_file_expand('nginx.conf', <<'EOF');

%%TEST_GLOBALS%%

daemon off;

events {
}

mail {
    auth_http  http://127.0.0.1:8080/mail/auth;

    limit_conn_zone $remote_addr zone=addr:1m;
    limit_conn_zone $remote_user zone=user:1m;
    limit_conn_zone $auth_http_domain zone=domain:1m;

    server {
        listen     127.0.0.1:8143;
        protocol   imap;
        limit_conn addr 1;
    }

    server {
        listen     127.0.0.1:8110;
        protocol   pop3;
        limit_conn user 1;
    }

    server {
        listen     127.0.0.1:8025;
        protocol   smtp;
        limit_conn domain 1;
        lingering_close off;
    }
}

http {
    %%TEST_GLOBALS_HTTP%%

    map $http_auth_protocol $port {
        imap %%PORT_8144%%;
        pop3 %%PORT_8111%%;
        smtp %%PORT_8026%%;
    }

    server {
        listen       127.0.0.1:8080;
        server_name  localhost;

        location = /mail/auth {
            add_header Auth-Status OK;
            add_header Auth-Server 127.0.0.1;
            add_header Auth-Port $port;
            add_header Auth-Pass "";
            add_header Auth-Wait 1;
            add_header Domain foo;
            return 204;
        }
    }
}

EOF

$t->run_daemon(\&Test::Nginx::IMAP::imap_test_daemon);
$t->run_daemon(\&Test::Nginx::POP3::pop3_test_daemon);
$t->run_daemon(\&Test::Nginx::SMTP::smtp_test_daemon);
$t->run();

$t->waitforsocket('127.0.0.1:' . port(8144));
$t->waitforsocket('127.0.0.1:' . port(8111));
$t->waitforsocket('127.0.0.1:' . port(8026));

###############################################################################

my ($s1, $s2);

# imap

$s1 = Test::Nginx::IMAP->new();
$s1->read();
$s1->send('a01 LOGIN test@example.com secret');
$s1->ok('imap first login');

$s2 = Test::Nginx::IMAP->new();
$s2->read();
$s2->send('a02 LOGIN test@example.com secret');
$s2->check(qr/^a02 NO/, 'imap second login rejected');

# pop3

$s1 = Test::Nginx::POP3->new();
$s1->read();
$s1->send('USER test@example.com');
$s1->read();
$s1->send('PASS secret');
$s1->ok('pop3 first login');

$s2 = Test::Nginx::POP3->new();
$s2->read();
$s2->send('USER test@example.com');
$s2->read();
$s2->send('PASS secret');
$s2->check(qr/^-ERR/, 'pop3 second login rejected');

# smtp

$s1 = Test::Nginx::SMTP->new();
$s1->read();
$s1->send('AUTH PLAIN ' . encode_base64("\0test\@example.com\0secret", ''));
$s1->authok('smtp first login');

TODO: {
todo_skip 'might coredump', 1
	unless $t->has_version('1.31.8') or $ENV{TEST_NGINX_UNSAFE};

# with lingering_close switched off, client connection might be closed
# in ngx_mail_send() called by ngx_mail_limit_conn_handler() for errors,
# and ngx_destroy_pool() in auth_http used to access already freed log
# for debug logging

$s2 = Test::Nginx::SMTP->new();
$s2->read();
$s2->send('AUTH PLAIN ' . encode_base64("\0test\@example.com\0secret", ''));
$s2->check(qr/^4.. /, 'smtp second login rejected');

}

###############################################################################
