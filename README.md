# x-mail

A mail client and a mail server for [x-lang](https://github.com/jonruttan/x-lang),
written in x, on the `mail` library ([x-lib-mail](https://github.com/jonruttan/x-lib-mail)).

x-mail holds two bundles: `mail-client`, declared by the root `bundle.xon`, and
`mail-server`, declared by `server/bundle.xon`.

## mail-client

`mail-client` reads a local Maildir in three panes:
the folders on the left, and on the right the folder's messages, newest first,
over the selected message. A message opened has a tab of its own. This first
version reads mail; it does not write, send or fetch it.

```sh
x -l mail-client -- ~/Maildir
```

The Maildir is the operand, else `$MAILDIR`, else `~/Maildir`. A path that is
not a Maildir (no `cur`, `new` and `tmp` in it) is reported and nothing is
made. Folders are Maildir++ dot folders.

### Keys

| Keys | |
|---|---|
| `j` `Down`, `k` `Up` | a line down, up, in the focused pane |
| `Space` `PgDn`, `b` `PgUp` | a page down, up |
| `g` `Home`, `G` `End` | the top, the bottom |
| `Tab` | the next of folders, list and preview |
| `F` | hide or show the folders |
| `Enter` | on a folder, its messages; on a message, open it in a tab |
| `J`, `K` | the next, the previous message |
| `Space` in the list | the preview a page on, then the next message |
| `]`, `[`, `1`-`9` | the next, the previous, that tab |
| `x` | close the tab (the folder view stays) |
| `?` | these keys |
| `Ctrl-L` | draw the screen again |
| `q` `Ctrl-C` | quit |

A message is marked seen when it is opened. The preview leaves it as it is.

## mail-server

`mail-server` takes mail for local users over SMTP and serves it over IMAP and
POP3, from Maildirs under one directory.

```sh
x -l mail-server -- --smtp 2525 --imap 1143 --pop3 1110 --pem key.pem /srv/mail
```

`ROOT/USER` is a user's Maildir; its root is the INBOX. `ROOT/passwd` holds a
line `USER:HASH` for each user who may log in, HASH a crypt(3) hash: `$6$`,
`$5$`, `$1$` or the traditional DES one, as `openssl passwd -6` or
`mkpasswd` makes them. The server reads the file and never writes it.

| Option | |
|---|---|
| `--smtp PORT` | SMTP: messages for users under ROOT |
| `--submission PORT` | SMTP submission: the same, after a login |
| `--imap PORT`, `--pop3 PORT` | IMAP, POP3 |
| `--tls-imap PORT`, `--tls-pop3 PORT` | IMAP, POP3 under TLS from the start |
| `--host ADDR` | listen on this IPv4 address only |
| `--pem FILE` | a key and its certificates: STARTTLS, STLS and TLS |
| `--auth-in-clear` | offer logins with no TLS |
| `--domain NAME` | a mail domain the server is for; may be given again |
| `--relay` | send users' mail for other domains on; needs `--domain` |
| `--dkim-key FILE` | sign relayed mail with this PEM private key, RSA or Ed25519; needs `--relay` |
| `--dkim-selector NAME` | the DKIM selector the key is published under |
| `--dkim-record` | print the DNS TXT record for `--dkim-key` and exit |
| `--dkim-key FILE` | sign relayed mail with this PEM private key, RSA or Ed25519; needs `--relay` |
| `--dkim-selector NAME` | the DKIM selector the key is published under |
| `--dkim-record` | print the DNS TXT record for `--dkim-key` and exit |

A protocol listens only when its option names a port; there are no default
ports. Logins are offered only under TLS unless `--auth-in-clear` is given.
Each message is delivered with `Return-Path` and `Received` first. Each
connection runs in a process of its own. The server runs in the foreground
until it is stopped.

With no `--domain`, every recipient is local: one who is not a user under
ROOT is refused. With `--domain`, an address with no `@` or at one of the
domains is local, and a user who logs in may send only as their own name at
one of them. Mail for any other domain is taken only from a user who logged
in, and only with `--relay`; otherwise it is refused.

Relayed mail waits in `ROOT/.queue` and goes to the domain's mail exchangers,
using STARTTLS where they offer it, without checking the certificate. A
message that cannot go yet is tried again every 30 minutes and given up
after 5 days. When it fails for good, the sender gets a delivery report in
their INBOX.

With `--dkim-key` and `--dkim-selector`, relayed mail is signed with DKIM
(RFC 6376) once, as it is queued, by an RSA or Ed25519 key in a PEM file. It
is signed for the domain of its `From` field when that is one of the
`--domain` names, else for the sender's. Mail delivered here is not signed.
`--dkim-record` prints the TXT record to publish at
`SELECTOR._domainkey.DOMAIN` for each domain:

```sh
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out dkim.pem
x -l mail-server -- --dkim-key dkim.pem --dkim-record
```

## Using it

Both bundles are installed under x's `bundles/` directory, with x-lib-mail
installed the same way:

```sh
make install
```

## Working on it

```sh
make check
make card
```

[docs/card.md](docs/card.md) is the card: the options, the panes and the keys
in tables, and the rows `make card` runs.

## Licence

MIT No Attribution.
