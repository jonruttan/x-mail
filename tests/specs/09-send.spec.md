# Sending
# @weight 1

mail-client/send: the settings, the message made ready to go, a session on a
script wire that plays the server, and the copy kept in Sent.  The times are
UTC; 1798387500 is Sun, 27 Dec 2026 16:05:00.

## the settings

### xon forms as an alist: a value, a bare flag, and forms of their own

```x
(import mail-client/send send-settings)
(import x/codec/xon)
(import x/type/assoc)
(def cfg (send-settings (Xon parse "(from \"Ann <ann@ex.org>\")\n(smtp (host \"h\") (port 2525) (insecure))")))
(def smtp (rest (Assoc find 'smtp cfg)))
(list (rest (Assoc find 'from cfg)) (rest (Assoc find 'host smtp)) (rest (Assoc find 'port smtp)) (rest (Assoc find 'insecure smtp)))
```
---
    ("Ann <ann@ex.org>" "h" 2525 #t)

### the server: STARTTLS on 587 unless the settings say otherwise, 465 for TLS from the start

```x
(import mail-client/send send-settings send-server)
(import x/codec/xon)
(def at (fn (_ text) (send-server (send-settings (Xon parse text)))))
(def a (at "(smtp (host \"mail.ex.org\") (user \"ann\"))"))
(def b (at "(smtp (host \"mail.ex.org\") (tls implicit))"))
(def c (at "(smtp (host \"127.0.0.1\") (port 2525) (tls none) (insecure))"))
(list (first a) (first (rest a)) (eq? (first (rest (rest a))) 'starttls) (first (rest (rest (rest a)))) (first (rest (rest (rest (rest a)))))
      (first (rest b)) (null? (first (rest (rest (rest b)))))
      (first (rest c)) (eq? (first (rest (rest c))) 'none) (first (rest (rest (rest (rest c))))))
```
---
    ("mail.ex.org" 587 #t "ann" #f 465 #t 2525 #t #t)

### no TLS, and no check of the certificate, only for a server on this machine

```x
(import mail-client/send send-settings send-server)
(import x/codec/xon)
(def why (fn (_ text) (guard (e (Err text e)) (send-server (send-settings (Xon parse text))))))
(list (why "(smtp (host \"mail.ex.org\") (tls none))")
      (why "(smtp (host \"mail.ex.org\") (insecure))")
      (why "(smtp (host \"mail.ex.org\") (tls sometimes))")
      (why "(from \"a@b\")")
      (why "(smtp (port 25))"))
```
---
    ("(tls none) is for a server on this machine, not mail.ex.org" "(insecure) is for a server on this machine, not mail.ex.org" "(tls ...) is starttls, implicit or none" "no (smtp ...) in the settings" "no (host ...) in (smtp ...)")

### the password: the command's output, its line end taken off

```x
(import mail-client/send send-settings send-password)
(import x/codec/xon)
(def cfg (send-settings (Xon parse "(smtp (host \"h\") (password-command \"printf 'pw\\\\n'\"))")))
(list (send-password cfg "ann" "h")
      (guard (e (Err text e)) (send-password (send-settings (Xon parse "(smtp (host \"h\") (password-command \"exit 3\"))")) "ann" "h")))
```
---
    ("pw" "password-command failed with status 3")

## the message

### an RFC 5322 date in local time, and a Message-ID at the sender's domain

```x
(import mail-client/send send-date send-message-id)
(def id (send-message-id 5 "ann@ex.org"))
(list (send-date 1798387500) (Str8 starts? "<5." id) (Str8 ends? "@ex.org>" id) (Str8 =? id (send-message-id 5 "ann@ex.org")))
```
---
    ("Sun, 27 Dec 2026 16:05:00 +0000" #t #t #f)

### From from the settings, a Date and a Message-ID added; To, Cc and Bcc the recipients, Bcc only in the copy

```x
(import mail-client/send send-settings send-prepare)
(import mail/message)
(import x/codec/xon)
(def cfg (send-settings (Xon parse "(from \"Ann <ann@ex.org>\")")))
(def p (send-prepare "To: Bo <bo@x.org>, cy@y.org\nCc: bo@x.org\nBcc: dee@z.org\nSubject: hi\n\nbody\n" cfg 1798387500))
(def sent (Message parse (first (rest (rest p)))))
(def copy (Message parse (first (rest (rest (rest p))))))
(list (first p) (first (rest p))
      (List map first (Message fields sent)) (List map first (Message fields copy))
      (Message field sent "Date") (Message body sent))
```
---
    ("ann@ex.org" ("bo@x.org" "cy@y.org" "dee@z.org") ("To" "Cc" "Subject" "From" "Date" "Message-ID") ("To" "Cc" "Bcc" "Subject" "From" "Date" "Message-ID") "Sun, 27 Dec 2026 16:05:00 +0000" "body\n")

### the message's own From, Date and Message-ID are kept

```x
(import mail-client/send send-prepare)
(import mail/message)
(def p (send-prepare "From: Cy <cy@y.org>\nDate: Mon, 1 Jan 2024 00:00:00 +0000\nMessage-ID: <a@b>\nTo: bo@x.org\n\nb" () 1798387500))
(def sent (Message parse (first (rest (rest p)))))
(list (first p) (Message field sent "From") (Message field sent "Date") (Message field sent "Message-ID"))
```
---
    ("cy@y.org" "Cy <cy@y.org>" "Mon, 1 Jan 2024 00:00:00 +0000" "<a@b>")

### no From anywhere, or no recipient, and nothing goes

```x
(import mail-client/send send-prepare)
(list (guard (e (Err text e)) (send-prepare "To: bo@x.org\n\nb" () 0))
      (guard (e (Err text e)) (send-prepare "From: a@b\nSubject: x\n\nb" () 0)))
```
---
    ("no From in the message, and no (from ...) in the settings" "no recipients: no address in To, Cc or Bcc")

## the session

### hello, the login, the message without its Bcc, then quit; the refused recipient answered

```x
(import mail-client/send send-settings send-server send-prepare send-over)
(import mail/smtp)
(import mail/wire)
(import x/codec/xon)
(def cfg (send-settings (Xon parse "(from \"Ann <ann@ex.org>\")\n(smtp (host \"127.0.0.1\") (tls none) (user \"ann\") (password-command \"printf pw\"))")))
(def p (send-prepare "To: bo@x.org, cy@y.org\nBcc: dee@z.org\n\nhi\n" cfg 1798387500))
(def w (Wire script "220 mx\r\n250-mx\r\n250 AUTH PLAIN\r\n235 ok\r\n250 ok\r\n250 ok\r\n550 no\r\n250 ok\r\n354 go\r\n250 ok\r\n221 bye\r\n"))
(def refused (send-over (Smtp client w) (send-server cfg) cfg p "me"))
(def out (Wire output w))
(list refused
      (Str8 starts? "EHLO me\r\nAUTH PLAIN AGFubgBwdw==\r\nMAIL FROM:<ann@ex.org>\r\nRCPT TO:<bo@x.org>\r\nRCPT TO:<cy@y.org>\r\nRCPT TO:<dee@z.org>\r\nDATA\r\n" out)
      (null? (Str8 index-of "Bcc" out))
      (Str8 ends? "hi\r\n.\r\nQUIT\r\n" out))
```
---
    ((("cy@y.org" 550 "no")) #t #t #t)

### STARTTLS asked for and not offered: nothing is sent, and the session is quit

```x
(import mail-client/send send-settings send-server send-prepare send-over)
(import mail/smtp)
(import mail/wire)
(import x/codec/xon)
(def cfg (send-settings (Xon parse "(from \"a@ex.org\")\n(smtp (host \"127.0.0.1\"))")))
(def w (Wire script "220 mx\r\n250 mx\r\n221 bye\r\n"))
(def why (guard (e (Err text e)) (send-over (Smtp client w) (send-server cfg) cfg (send-prepare "To: b@x\n\nb" cfg 0) "me")))
(list why (Wire output w))
```
---
    ("127.0.0.1 does not offer STARTTLS: (tls none) is for a server on this machine" "EHLO me\r\nQUIT\r\n")

### the server's refusal is what the failure says

```x
(import mail-client/send send-settings send-server send-prepare send-over)
(import mail/smtp)
(import mail/wire)
(import x/codec/xon)
(def cfg (send-settings (Xon parse "(from \"a@ex.org\")\n(smtp (host \"127.0.0.1\") (tls none))")))
(def w (Wire script "220 mx\r\n250 mx\r\n451 4.3.0 later\r\n221 bye\r\n"))
(guard (e (Err text e)) (send-over (Smtp client w) (send-server cfg) cfg (send-prepare "To: b@x\n\nb" cfg 0) "me"))
```
---
    "Smtp: MAIL: 451 4.3.0 later"

## the copy

### kept in Sent, made where it is not there, marked seen

```x
(import mail-client/send send-keep!)
(import mail/maildir)
(def root (spec-maildir))
(def e (send-keep! root "To: b@x\r\n\r\nhi\n"))
(def r (list (Maildir folders root) (Maildir read root (list "Sent") e) (List includes? 'seen (Maildir flags e))))
(spec-rm root)
r
```
---
    ((("INBOX") ("Sent")) "To: b@x\r\n\r\nhi\n" #t)

## the command line

### --send with more than one FILE is a usage error; settings that are not there, a failure

```x
(import mail-client/cli client-main client-send)
(def root (spec-maildir))
(def r (list (client-main (list "--send" "a" "b")) (client-send root "/no/such/config.xon" "/no/such/message")))
(spec-rm root)
r
```
---
    (2 1)
