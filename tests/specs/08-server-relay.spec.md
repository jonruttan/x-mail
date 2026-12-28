# The relay
# @weight 15
# @timeout-scale 4

mail-server/serve's rules for local and remote addresses, mail-server/queue,
and mail-server/relay sending to another server on loopback.

The other side is two processes of their own, each started by a case and
stopped at its end. The name server is tests/fake-dns.x, which answers from
a table the case writes. The mail exchanger is the application,
`x -l mail-server`, for a root with bob; what it delivers into bob's INBOX
is what the relay sent. As in 07-server-wire, the fixture copies the server
into a directory that is not committed, tests/bundles/relay, with mail, the
library, linked beside it, and an RSA key from openssl serves STARTTLS.

## the fixture

### a key, the bundles, roots for each side, and the processes for each case

```x
(import mail-server/serve server-local? server-sender? server-recipient? server-deliver server-session)
(import mail-server/queue queue-dir queue-wake-path queue-ready! queue-add! queue-envelope queue-message
        queue-claim! queue-recover! queue-waiting)
(import mail-server/relay relay-retry relay-hosts relay-try relay-notice relay-entry relay-scan!)
(import x/sys/socket)
(import x/sys/posix)
(import x/sys/proc)
(import x/sys/file)
(import x/codec/crypt)
(import x/type/assoc)
(import x/net/dns)
(import mail/maildir)
(import mail/wire)
(def %rl-dir (Str8 append "/tmp/x-mail-relay-" (%number->str (Sys getpid))))
(Proc run! (list "/bin/sh" "-c"
  (Str8 append "mkdir -p " %rl-dir " && cd " %rl-dir
    " && openssl req -x509 -newkey rsa:2048 -nodes -keyout rsa.key -out rsa.crt -days 1 -subj /CN=other >/dev/null 2>&1"
    " && cat rsa.key rsa.crt > rsa.pem")))
(def %rl-x (Sys getenv "X"))
(def %rl-bundles (Str8 append (Sys getcwd) "/tests/bundles/relay"))
(def %rl-fake-dns (Str8 append (Sys getcwd) "/tests/fake-dns.x"))
; the library's root: the directory under %bundle-dir whose bundle.xon names mail
(def %rl-mail
  (first
    (List filter
      (fn (_ d) (let ((xon (Str8 append d "/bundle.xon")))
                  (if (eq? (guard (_ ()) (File type xon)) 'file) (not (null? (Str8 index-of "(name \"mail\")" (File read-all xon)))) #f)))
      (List map (fn (_ n) (Str8 append %bundle-dir "/" n)) (File list-dir %bundle-dir)))))
(Proc run! (list "/bin/sh" "-c"
  (Str8 append "rm -rf " %rl-bundles "/mail-server && mkdir -p " %rl-bundles "/mail-server"
    " && cp server/bundle.xon " %rl-bundles "/mail-server/ && cp -R lib " %rl-bundles "/mail-server/")))
(guard (_ ()) (File unlink (Str8 append %rl-bundles "/mail")))
(File symlink %rl-mail (Str8 append %rl-bundles "/mail"))
; a root with USER, password pw
(def %rl-root
  (fn (_ user)
    (def root (spec-maildir))
    (File mkdir (Str8 append root "/" user) 448)
    (Maildir create! (Str8 append root "/" user) (list "INBOX"))
    (File write-all (Str8 append root "/passwd") (Str8 append user ":" (Crypt sha512 "pw" "rounds=1000$saltsalt") "\n"))
    root))
(def %rl-q (fn (_ s) (Str8 append "'" s "'")))
; a question's bytes, as hex: the name, the type and class IN
(def %rl-qhex
  (fn (_ name type) (let ((q (Dns query 0 name type))) (Bytes hex (Bytes sub q 12 (- (Bytes length q) 12))))))
; a name's bytes, as hex: a question's, its type and class taken off
(def %rl-name (fn (_ name) (let ((h (%rl-qhex name 'a))) (Str8 sub 0 (- (Str8 length h) 8) h))))
(def %rl-hex2 (fn (_ n) (let ((h (%number->str n 16))) (if (< n 16) (Str8 append "0" h) h))))
(def %rl-a (fn (_ quad) (pair 1 (Str8 join "" (List map (fn (_ p) (%rl-hex2 (%str->number p))) (Str8 split "." quad))))))
(def %rl-mx (fn (_ pref host) (pair 15 (Str8 append "00" (%rl-hex2 pref) (if (str=? host ".") "00" (%rl-name host))))))
; loopback ports nothing listens on: bound, read and let go
(def %rl-free-udp (fn (_) (let ((fd (Socket udp-bind 0))) (def p (Socket local-port fd)) (Socket close fd) p)))
(def %rl-free-tcp (fn (_) (let ((l (Socket tcp-listen-on "127.0.0.1" 0))) (def p (Socket local-port l)) (Socket close l) p)))
; CMD in a session of its own: its pid
(def %rl-spawn
  (fn (_ cmd)
    (Heap collect)
    (def pid (Sys fork))
    (when (= pid 0) (do (Sys setsid) (Sys exec "/bin/sh" (list "-c" cmd)) (Sys exit 127)))
    pid))
; poll READY? every 100 ms for up to a minute; raise with LOG's text past it
(def %rl-until
  (fn (_ ready? log what)
    (let go ((k 600))
      (match
        ((ready?) #t)
        ((< k 1) (Err raise 'io (Str8 append what " did not start: " (guard (_ "") (File read-all log)))))
        (#t (do (Sys usleep 100000) (Heap collect) (go (- k 1))))))))
(def %rl-n 0)
(def %rl-file (fn (_ what) (do (set! %rl-n (+ %rl-n 1)) (Str8 str %rl-dir "/" what "-" %rl-n))))
(def %rl-in-share (fn (_ s) (Str8 append "cd \"$(" (%rl-q %rl-x) " --share-dir)\" && exec env " s)))
; a name server answering from TABLE, each (QUESTION-HEX ANSWER ...), each
; answer (TYPE . RDATA-HEX): (PID . PORT)
(def %rl-dns
  (fn (_ table)
    (def file (%rl-file "dns"))
    (File write-all file
      (Str8 join ""
        (List map (fn (_ t) (Str8 append (Str8 join " " (pair (first t) (List map (fn (_ a) (Str8 str (first a) ":" (rest a))) (rest t)))) "\n"))
                  table)))
    (def port (%rl-free-udp))
    (def log (Str8 append file ".log"))
    (def pid
      (%rl-spawn
        (%rl-in-share
          (Str8 join " " (list (%rl-q (Str8 append "FAKE_DNS_PORT=" (%number->str port))) (%rl-q (Str8 append "FAKE_DNS_TABLE=" file))
                               (%rl-q %rl-x) "-q -f" (%rl-q %rl-fake-dns) "2>" (%rl-q log))))))
    (%rl-until (fn (_) (File exists? (Str8 append file ".ready"))) log "the name server")
    (pair pid port)))
; the application for ROOT, SMTP on a loopback port, with the options ARGS: (PID . PORT)
(def %rl-mx-server
  (fn (_ root args)
    (def port (%rl-free-tcp))
    (def log (Str8 append (%rl-file "mx") ".log"))
    (def pid
      (%rl-spawn
        (%rl-in-share
          (Str8 join " "
            (List append
              (list (%rl-q (Str8 append "X_BUNDLE_DIR=" %rl-bundles)) (%rl-q %rl-x)
                    "--allow-bundle-skew -l mail-server -- --host 127.0.0.1 --smtp" (%number->str port))
              args (list (%rl-q root) "2>" (%rl-q log)))))))
    (%rl-until
      (fn (_) (let ((fd (guard (_ -1) (Socket tcp-connect "127.0.0.1" port)))) (if (< fd 0) #f (do (Socket close fd) #t))))
      log "the mail server")
    (pair pid port)))
(def %rl-stop (fn (_ child) (do (Sys kill (- 0 (first child)) 15) (Sys wait (first child)))))
(def %rl-cfg
  (fn (_ root dns mx)
    (list (pair 'root root) (pair 'name "mx.here.example") (pair 'domains (list "here.example")) (list 'relay)
          (pair 'dns (list (pair 'servers (list "127.0.0.1")) (pair 'port (rest dns)) (pair 'timeout 2) (pair 'attempts 1)))
          (pair 'smtp-port (rest mx)))))
; there.example's exchanger is mx.there.example, on loopback
(def %rl-there
  (list (list (%rl-qhex "there.example" 'mx) (%rl-mx 10 "mx.there.example"))
        (list (%rl-qhex "mx.there.example" 'a) (%rl-a "127.0.0.1"))))
(def %rl-env
  (fn (_ to first-at)
    (list (pair 'from "ann@here.example") (pair 'user "ann") (pair 'domain "there.example") (pair 'to to)
          (pair 'first first-at) (pair 'next first-at) (pair 'tries 0))))
; the texts of USER's INBOX messages under ROOT
(def %rl-inbox
  (fn (_ root user)
    (def dir (Str8 append root "/" user "/new"))
    (List map (fn (_ n) (File read-all (Str8 append dir "/" n))) (File list-dir dir))))
(def %rl-lines-led
  (fn (_ text heads) (List filter (fn (_ l) (List any? (fn (_ h) (Str8 starts? h l)) heads)) (Str8 split "\n" text))))
(def %rl-has? (fn (_ text part) (not (null? (Str8 index-of part text)))))
(list (%rl-qhex "a.bc" 'mx) (rest (%rl-a "10.0.0.1")) (rest (%rl-mx 10 "a.bc")) (rest (%rl-mx 0 "."))
      (Str8 starts? "-----BEGIN" (File read-all (Str8 append %rl-dir "/rsa.pem"))) (str? %rl-mail))
```
---
    ("016102626300000f0001" "0a000001" "000a016102626300" "000000" #t #t)

## local and remote

### with domains: no @ or one of them is local, case ignored; a user sends as their own address; a remote recipient for a login only, with the relay on

```x
(def root (%rl-root "ann"))
(def cfg (list (pair 'root root) (pair 'domains (list "here.example")) (list 'relay)))
(def off (list (pair 'root root) (pair 'domains (list "here.example"))))
(def none (list (pair 'root root)))
(def r (list
  (List map (fn (_ a) (server-local? cfg a)) (list "ann" "ann@here.example" "ann@HERE.Example" "bob@there.example"))
  (server-local? none "ann@there.example")
  (List map (fn (_ f) (server-sender? cfg f "ann")) (list "ann@here.example" "ann@Here.Example" "bob@here.example" "ann@there.example" "" "ann"))
  (list (server-recipient? cfg "ann@here.example" ())
        (server-recipient? cfg "zed@here.example" "ann")
        (server-recipient? cfg "bob@there.example" "ann")
        (server-recipient? cfg "bob@there.example" ())
        (server-recipient? off "bob@there.example" "ann"))))
(spec-rm root)
r
```
---
    ((#t #t #t #f) #t (#t #t #f #f #f #f) (#t #f #t #f #f))

### a session: MAIL as another address refused after a login, a remote recipient taken; without a login, any sender and no remote recipient

```x
(def root (%rl-root "ann"))
(def cfg (list (pair 'root root) (pair 'name "mx") (pair 'domains (list "here.example")) (list 'relay) (list 'auth-in-clear)))
(def codes
  (fn (_ protocol script)
    (def w (Wire script script))
    (server-session protocol w cfg ())
    (List map (fn (_ l) (if (< 2 (Str8 length l)) (Str8 sub 0 3 l) l)) (Str8 split "\r\n" (Wire output w)))))
; AGFubgBwdw== is NUL ann NUL pw
(def r (list
  (codes 'submission "EHLO c\r\nAUTH PLAIN AGFubgBwdw==\r\nMAIL FROM:<bob@here.example>\r\nMAIL FROM:<ann@here.example>\r\nRCPT TO:<bob@there.example>\r\nQUIT\r\n")
  (codes 'smtp "HELO c\r\nMAIL FROM:<zed@else.example>\r\nRCPT TO:<bob@there.example>\r\nRCPT TO:<ann@here.example>\r\nQUIT\r\n")))
(spec-rm root)
r
```
---
    (("220" "250" "250" "250" "250" "250" "235" "550" "250" "250" "221" "") ("220" "250" "250" "550" "250" "221" ""))

## the queue

### an entry's envelope and message read back; a claim taken once; a claimed entry put back by recover

```x
(def root (%rl-root "ann"))
(def name (queue-add! root (%rl-env (list "bob@there.example" "cy@there.example") 100) "Subject: hi\n\nbody\n"))
(def path (Str8 append (queue-dir root) "/new/" name))
(def env (queue-envelope path))
(def got (list (Assoc get 'from env) (Assoc get 'user env) (Assoc get 'domain env) (Assoc get 'to env)
               (Assoc get 'first env) (Assoc get 'tries env) (str=? (queue-message path) "Subject: hi\n\nbody\n")))
(def c1 (queue-claim! root name))
(def c2 (queue-claim! root name))
(def waiting (queue-waiting root))
(def n (queue-recover! root))
(def r (list got (str? c1) c2 waiting n (str=? (first (queue-waiting root)) name)))
(spec-rm root)
r
```
---
    (("ann@here.example" "ann" "there.example" ("bob@there.example" "cy@there.example") 100 0 #t) #t () () 1 #t)

## routes

### the exchangers from the lowest preference; the domain itself with none; a null MX

```x
(def root (%rl-root "ann"))
(def dns (%rl-dns (list (list (%rl-qhex "there.example" 'mx) (%rl-mx 20 "b.there.example") (%rl-mx 10 "a.there.example"))
                        (list (%rl-qhex "none.example" 'mx) (%rl-mx 0 ".")))))
(def cfg (%rl-cfg root dns (pair 0 25)))
(def r (guard (e (list (Err label e) (Err text e)))
  (list (relay-hosts "there.example" cfg) (relay-hosts "plain.example" cfg) (relay-hosts "none.example" cfg))))
(%rl-stop dns)
(spec-rm root)
r
```
---
    (("a.there.example" "b.there.example") ("plain.example") 'null)

## sending

### a try: the message to the exchanger, its trace led by this server's name; an unknown recipient refused for good

```x
(def root (%rl-root "ann"))
(def there (%rl-root "bob"))
(def dns (%rl-dns %rl-there))
(def mx (%rl-mx-server there ()))
(def r (guard (e (list (Err label e) (Err text e)))
  (relay-try (%rl-cfg root dns mx) (%rl-env (list "bob@there.example" "no@there.example") 100) "Subject: hi\n\nbody\n")))
(%rl-stop mx)
(%rl-stop dns)
(def got (%rl-inbox there "bob"))
(def out (list r (List length got) (%rl-lines-led (first got) (list "Return-Path" "Received" "Subject"))))
(spec-rm root)
(spec-rm there)
out
```
---
    (((("no@there.example" . "550 5.1.1 No such recipient here")) () "550 5.1.1 No such recipient here") 1 ("Return-Path: <ann@here.example>" "Received: from mx.here.example ([127.0.0.1])" "Subject: hi"))

### STARTTLS where the exchanger offers it, its certificate not checked

```x
(def root (%rl-root "ann"))
(def there (%rl-root "bob"))
(def dns (%rl-dns %rl-there))
(def mx (%rl-mx-server there (list "--pem" (%rl-q (Str8 append %rl-dir "/rsa.pem")))))
(def r (guard (e (list (Err label e) (Err text e)))
  (relay-try (%rl-cfg root dns mx) (%rl-env (list "bob@there.example") 100) "Subject: hi\n\nbody\n")))
(%rl-stop mx)
(%rl-stop dns)
(def got (%rl-inbox there "bob"))
(def out (list r (List length got) (%rl-has? (first got) " with ESMTPS; ")))
(spec-rm root)
(spec-rm there)
out
```
---
    ((() () ()) 1 #t)

### delivery: a local copy with Return-Path; the remote one queued with Received only, the sender woken; a scan sends it

```x
(def root (%rl-root "ann"))
(def there (%rl-root "bob"))
(def dns (%rl-dns %rl-there))
(def mx (%rl-mx-server there ()))
(def cfg (%rl-cfg root dns mx))
(queue-ready! root)
(def wake (Socket unix-dgram-bind (queue-wake-path root)))
(def r (guard (e (list (Err label e) (Err text e)))
  (do ((server-deliver cfg (pair "127.0.0.1" 4000))
        "ann@here.example" (list "ann@here.example" "bob@there.example") "Subject: hi\r\n\r\nbody\r\n"
        (list (pair 'hello "c") (pair 'tls #f) (pair 'user "ann")))
      (def woken? (not (null? (Sys poll (list (pair wake (list 'in))) 0))))
      (def waiting (queue-waiting root))
      (def entry (queue-message (Str8 append (queue-dir root) "/new/" (first waiting))))
      (def tried (relay-scan! cfg (Sys now)))
      (list woken? (List length waiting)
            (List map (fn (_ l) (Str8 sub 0 9 l)) (%rl-lines-led entry (list "Return-Path" "Received")))
            (List map (fn (_ l) (Str8 sub 0 9 l)) (%rl-lines-led (first (%rl-inbox root "ann")) (list "Return-Path" "Received")))
            tried (queue-waiting root) (List length (%rl-inbox there "bob"))))))
(Socket close wake)
(%rl-stop mx)
(%rl-stop dns)
(spec-rm root)
(spec-rm there)
r
```
---
    (#t 1 ("Received:") ("Return-Pa" "Received:") 1 () 1)

### a 4yz: the entry put back for later, tried once more, the reply kept

```x
(def root (%rl-root "ann"))
(def there (%rl-root "bob"))
; bob's Maildir takes no file: the exchanger answers 451
(File chmod (Str8 append there "/bob/tmp") 320)
(def dns (%rl-dns %rl-there))
(def mx (%rl-mx-server there ()))
(def cfg (%rl-cfg root dns mx))
(def name (queue-add! root (%rl-env (list "bob@there.example") 100) "Subject: hi\n\nbody\n"))
(def r (guard (e (list (Err label e) (Err text e)))
  (do (relay-entry cfg (queue-claim! root name) 200)
      (def again (queue-waiting root))
      (def env (queue-envelope (Str8 append (queue-dir root) "/new/" (first again))))
      (list (List length again) (Assoc get 'to env) (Assoc get 'tries env) (= (Assoc get 'next env) (+ 200 relay-retry))
            (Assoc get 'last env) (%rl-inbox root "ann")))))
(%rl-stop mx)
(%rl-stop dns)
(File chmod (Str8 append there "/bob/tmp") 448)
(spec-rm root)
(spec-rm there)
r
```
---
    (1 ("bob@there.example") 1 #t "451 4.3.0 The message could not be delivered" ())

### past five days a 4yz gives up: a notice with 4.4.7 in ann's INBOX, the queue empty

```x
(def root (%rl-root "ann"))
(def there (%rl-root "bob"))
(File chmod (Str8 append there "/bob/tmp") 320)
(def dns (%rl-dns %rl-there))
(def mx (%rl-mx-server there ()))
(def cfg (%rl-cfg root dns mx))
(def name (queue-add! root (%rl-env (list "bob@there.example") 100) "Subject: hi\n\nbody\n"))
(def r (guard (e (list (Err label e) (Err text e)))
  (do (relay-entry cfg (queue-claim! root name) (+ 100 432000))
      (def notice (%rl-inbox root "ann"))
      (list (queue-waiting root) (List length notice)
            (%rl-lines-led (first notice) (list "To:" "Final-Recipient:" "Action:" "Status:" "Diagnostic-Code:"))))))
(%rl-stop mx)
(%rl-stop dns)
(File chmod (Str8 append there "/bob/tmp") 448)
(spec-rm root)
(spec-rm there)
r
```
---
    (() 1 ("To: <ann@here.example>" "Final-Recipient: rfc822; bob@there.example" "Action: failed" "Status: 4.4.7"))

### a null MX fails at once: 5.1.10, no diagnostic code, no mail server asked

```x
(def root (%rl-root "ann"))
(def dns (%rl-dns (list (list (%rl-qhex "there.example" 'mx) (%rl-mx 0 ".")))))
(def cfg (%rl-cfg root dns (pair 0 1)))
(def name (queue-add! root (%rl-env (list "bob@there.example") 100) "Subject: hi\n\nbody\n"))
(def r (guard (e (list (Err label e) (Err text e)))
  (do (relay-entry cfg (queue-claim! root name) 100)
      (list (queue-waiting root) (%rl-lines-led (first (%rl-inbox root "ann")) (list "Status:" "Diagnostic-Code:"))))))
(%rl-stop dns)
(spec-rm root)
r
```
---
    (() ("Status: 5.1.10"))

## signing

### the domain signed for: the From field's where it is ours, else the envelope sender's, else none

```x
(import mail-server/serve server-dkim-domain server-sign)
(def cfg (list (pair 'domains (list "here.example"))))
(list (server-dkim-domain cfg "ann@here.example" "From: Ann <ann@HERE.example>\n\nx\n")
      (server-dkim-domain cfg "ann@here.example" "From: x@else.example\n\nx\n")
      (server-dkim-domain cfg "x@else.example" "From: y@else.example\n\nx\n")
      (server-dkim-domain cfg "ann@here.example" "no colon here\n\nx\n")
      (server-sign cfg "ann@here.example" "From: ann@here.example\n\nx\n"))
```
---
    ("here.example" "here.example" () "here.example" "")

### with a key, relayed mail is signed once as it is queued; the exchanger's copy checks under the key's record

```x
(import mail/dkim)
(import x/net/x509)
(def root (%rl-root "ann"))
(def there (%rl-root "bob"))
(def dns (%rl-dns %rl-there))
(def mx (%rl-mx-server there ()))
(def key (X509 private-key (File read-all (Str8 append %rl-dir "/rsa.key"))))
(def cfg (List append (%rl-cfg root dns mx) (list (pair 'dkim (pair "mail" key)))))
(queue-ready! root)
(def r (guard (e (list (Err label e) (Err text e)))
  (do ((server-deliver cfg (pair "127.0.0.1" 4000))
        "ann@here.example" (list "ann@here.example" "bob@there.example")
        "From: Ann <ann@here.example>\r\nTo: bob@there.example\r\nSubject: hi\r\n\r\nbody\r\n"
        (list (pair 'hello "c") (pair 'tls #f) (pair 'user "ann")))
      (def tried (relay-scan! cfg (Sys now)))
      (def got (first (%rl-inbox there "bob")))
      (list tried
            (List length (%rl-lines-led got (list "DKIM-Signature")))
            (%rl-has? got "d=here.example;") (%rl-has? got "s=mail;")
            (Dkim verify got (Dkim record key))
            (List length (%rl-lines-led (first (%rl-inbox root "ann")) (list "DKIM-Signature")))))))
(%rl-stop mx)
(%rl-stop dns)
(spec-rm root)
(spec-rm there)
r
```
---
    (1 1 #t #t #t 0)

## the notice

### RFC 3464: a report of the delivery status, the recipient's reply as its diagnostic, the message's header

```x
(def cfg (list (pair 'root "/r") (pair 'name "mx.here.example")))
(def text (relay-notice cfg (%rl-env (list "bob@there.example") 0) (list (pair "bob@there.example" "550 5.1.1 no such user")) "Subject: hi\nFrom: ann\n\nbody\n" 0))
(%rl-lines-led text (list "Return-Path" "From:" "Subject:" "Content-Type: text" "Content-Type: message" "Reporting-MTA:" "Arrival-Date:" "Final-Recipient:" "Status:" "Diagnostic-Code:" "  bob"))
```
---
    ("Return-Path: <>" "From: Mail Delivery System <MAILER-DAEMON@mx.here.example>" "Subject: Undelivered Mail Returned to Sender" "Content-Type: text/plain; charset=us-ascii" "  bob@there.example: 550 5.1.1 no such user" "Content-Type: message/delivery-status" "Reporting-MTA: dns; mx.here.example" "Arrival-Date: Thu, 01 Jan 1970 00:00:00 +0000" "Final-Recipient: rfc822; bob@there.example" "Status: 5.1.1" "Diagnostic-Code: smtp; 550 5.1.1 no such user" "Content-Type: text/rfc822-headers" "Subject: hi" "From: ann")
