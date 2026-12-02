# The server's sessions
# @weight 3

mail-server/serve on script wires: the date and trace fields delivery adds,
an SMTP session delivering to a user's INBOX, submission asking for a login,
and IMAP and POP3 logins against the passwd file. A reply is shown by its
first word, a tagged IMAP reply by its tag and status.

## the fixture

### a server root with ann, whose password is pw, and a configuration over it

```x
(import mail-server/serve server-date server-trace server-deliver server-session server-accept server-start)
(import x/sys/file)
(import x/codec/crypt)
(import mail/maildir)
(import mail/wire)
(def %ss-root
  (fn (_)
    (def root (spec-maildir))
    (File mkdir (Str8 append root "/ann") 448)
    (Maildir create! (Str8 append root "/ann") (list "INBOX"))
    (File write-all (Str8 append root "/passwd") (Str8 append "ann:" (Crypt sha512 "pw" "rounds=1000$saltsalt") "\n"))
    root))
(def %ss-cfg (fn (_ root . more) (List append (list (pair 'root root) (pair 'name "mx")) more)))
; the session's replies, each by its first word
(def %ss-words
  (fn (_ protocol script cfg)
    (def out (Wire output (server-session protocol (Wire script script) cfg (pair "127.0.0.1" 4000))))
    (List map (fn (_ l) (first (Str8 split " " l)))
      (List filter (fn (_ l) (not (Str8 =? l ""))) (Str8 split "\r\n" out)))))
(def %ss-tagged
  (fn (_ script cfg)
    (def out (Wire output (server-session 'imap (Wire script script) cfg ())))
    (List map (fn (_ l) (let ((w (Str8 split " " l))) (Str8 append (first w) " " (first (rest w)))))
      (List filter (fn (_ l) (Str8 starts? "a" l)) (Str8 split "\r\n" out)))))
(str? (%ss-root))
```
---
    #t

## dates and trace fields

### RFC 5322 date-times in UTC

```x
(import mail-server/serve server-date server-trace server-deliver server-session server-accept server-start)
(List map server-date (list 0 31536000 1000000000))
```
---
    ("Thu, 01 Jan 1970 00:00:00 +0000" "Fri, 01 Jan 1971 00:00:00 +0000" "Sun, 09 Sep 2001 01:46:40 +0000")

### Return-Path and Received; ESMTP, S under TLS, A after a login; no address when none is known

```x
(import mail-server/serve server-date server-trace server-deliver server-session server-accept server-start)
(def show (fn (_ t) (Str8 split "\n" (Str8 replace "\t" "<TAB>" t))))
(list
  (show (server-trace "a@x" (list (pair 'hello "c.example") (pair 'tls #f) (pair 'user ())) (pair "127.0.0.1" 4000) "mx" 0))
  (show (server-trace "" (list (pair 'hello "c.example") (pair 'tls #t) (pair 'user "ann")) () "mx" 0)))
```
---
    (("Return-Path: <a@x>" "Received: from c.example ([127.0.0.1])" "<TAB>by mx with ESMTP; Thu, 01 Jan 1970 00:00:00 +0000" "") ("Return-Path: <>" "Received: from c.example" "<TAB>by mx with ESMTPSA; Thu, 01 Jan 1970 00:00:00 +0000" ""))

## SMTP

### a message for ann goes to her INBOX with the trace first and LF line ends; a recipient who is not a user is refused

```x
(import mail-server/serve server-date server-trace server-deliver server-session server-accept server-start)
(def root (%ss-root))
(def words
  (%ss-words 'smtp
    "HELO c.example\r\nMAIL FROM:<a@x>\r\nRCPT TO:<ann@here>\r\nRCPT TO:<zed@here>\r\nDATA\r\nSubject: hi\r\n\r\nbody\r\n.\r\nQUIT\r\n"
    (%ss-cfg root)))
(def box (Str8 append root "/ann"))
(def entries (Maildir messages box (list "INBOX")))
(def lines (Str8 split "\n" (Maildir read box (list "INBOX") (first entries))))
(def received (first (rest (rest lines))))
(def r (list words (List length entries)
             (first lines) (first (rest lines))
             (Str8 replace "\t" "<TAB>" (Str8 sub 0 (Str8 index-of ";" received) received))
             (rest (rest (rest lines)))))
(spec-rm root)
r
```
---
    (("220" "250" "250" "250" "550" "354" "250" "221") 1 "Return-Path: <a@x>" "Received: from c.example ([127.0.0.1])" "<TAB>by mx with ESMTP" ("Subject: hi" "" "body" ""))

### submission refuses MAIL before a login

```x
(import mail-server/serve server-date server-trace server-deliver server-session server-accept server-start)
(def root (%ss-root))
(def r (%ss-words 'submission "HELO c.example\r\nMAIL FROM:<a@x>\r\nQUIT\r\n" (%ss-cfg root)))
(spec-rm root)
r
```
---
    ("220" "250" "530" "221")

## POP3

### in the clear when asked: the right password logs in, a wrong one does not

```x
(import mail-server/serve server-date server-trace server-deliver server-session server-accept server-start)
(def root (%ss-root))
(def r (list (%ss-words 'pop3 "USER ann\r\nPASS pw\r\nSTAT\r\nQUIT\r\n" (%ss-cfg root (list 'auth-in-clear)))
             (%ss-words 'pop3 "USER ann\r\nPASS px\r\nQUIT\r\n" (%ss-cfg root (list 'auth-in-clear)))))
(spec-rm root)
r
```
---
    (("+OK" "+OK" "+OK" "+OK" "+OK") ("+OK" "+OK" "-ERR" "+OK"))

### with no TLS and no auth-in-clear there is no login

```x
(import mail-server/serve server-date server-trace server-deliver server-session server-accept server-start)
(def root (%ss-root))
(def r (%ss-words 'pop3 "USER ann\r\nPASS pw\r\nQUIT\r\n" (%ss-cfg root)))
(spec-rm root)
r
```
---
    ("+OK" "-ERR" "-ERR" "+OK")

## IMAP

### LOGIN in the clear when asked: the right password, then a wrong one

```x
(import mail-server/serve server-date server-trace server-deliver server-session server-accept server-start)
(def root (%ss-root))
(def r (list (%ss-tagged "a1 LOGIN ann pw\r\na2 LOGOUT\r\n" (%ss-cfg root (list 'auth-in-clear)))
             (%ss-tagged "a1 LOGIN ann px\r\na2 LOGOUT\r\n" (%ss-cfg root (list 'auth-in-clear)))))
(spec-rm root)
r
```
---
    (("a1 OK" "a2 OK") ("a1 NO" "a2 OK"))

## protocols

### a protocol the server does not have raises

```x
(import mail-server/serve server-date server-trace server-deliver server-session server-accept server-start)
(guard (e (Err label e)) (server-session 'gopher (Wire script "") (%ss-cfg "/tmp") ()))
```
---
    'value
