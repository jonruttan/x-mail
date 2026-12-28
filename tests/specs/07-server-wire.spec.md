# The server over sockets
# @weight 15
# @timeout-scale 4

The application itself, `x -l mail-server`, runs in a process of its own on
loopback ports, in a session of its own so that one signal ends it with its
listeners and their connections; the x-lib-mail clients run here. Under TLS
the key is an RSA one openssl makes for the run.

The server is found in tests/bundles, which is not committed: the fixture
copies server/bundle.xon and lib/ into tests/bundles/mail-server and links
mail, the library, beside it from where the harness found it. A fixed
directory keeps the server's state image current across runs, written once
per change: a boot from it is about 120 MB, one from source about 1.2 GB.
The files are copies, not links, because the image's key walks the bundle's
directory without following a link inside it, and an edit through one would
leave the image as it was. The x that runs the suite, $X, runs the server, from the directory
`$X --share-dir` names: a checkout's x.sh finds its lib/ from there.

## the fixture

### a key for the run, a root with ann, the bundles, and a server for each case

```x
(import mail-server/serve server-trace server-deliver server-session server-accept server-start)
(import x/sys/socket)
(import x/sys/posix)
(import x/sys/proc)
(import x/sys/file)
(import x/codec/crypt)
(import x/type/assoc)
(import x/net/tls13)
(import mail/message)
(import mail/maildir)
(import mail/smtp)
(import mail/pop3)
(def %sw-dir (Str8 append "/tmp/x-mail-server-" (%number->str (Sys getpid))))
(Proc run! (list "/bin/sh" "-c"
  (Str8 append "mkdir -p " %sw-dir " && cd " %sw-dir
    " && openssl req -x509 -newkey rsa:2048 -nodes -keyout rsa.key -out rsa.crt -days 1 -subj /CN=localhost >/dev/null 2>&1"
    " && cat rsa.key rsa.crt > rsa.pem")))
; the engines built once, before any child is forked
(Tls13 ready!)
(def %sw-pem-file (Str8 append %sw-dir "/rsa.pem"))
(def %sw-x (Sys getenv "X"))
(def %sw-bundles (Str8 append (Sys getcwd) "/tests/bundles"))
; the library's root: the directory under %bundle-dir whose bundle.xon names mail
(def %sw-mail
  (first
    (List filter
      (fn (_ d) (let ((xon (Str8 append d "/bundle.xon")))
                  (if (eq? (guard (_ ()) (File type xon)) 'file) (not (null? (Str8 index-of "(name \"mail\")" (File read-all xon)))) #f)))
      (List map (fn (_ n) (Str8 append %bundle-dir "/" n)) (File list-dir %bundle-dir)))))
(Proc run! (list "/bin/sh" "-c"
  (Str8 append "rm -rf " %sw-bundles "/mail-server && mkdir -p " %sw-bundles "/mail-server"
    " && cp server/bundle.xon " %sw-bundles "/mail-server/ && cp -R lib " %sw-bundles "/mail-server/")))
(guard (_ ()) (File unlink (Str8 append %sw-bundles "/mail")))
(File symlink %sw-mail (Str8 append %sw-bundles "/mail"))
(def %sw-root
  (fn (_)
    (def root (spec-maildir))
    (File mkdir (Str8 append root "/ann") 448)
    (Maildir create! (Str8 append root "/ann") (list "INBOX"))
    (File write-all (Str8 append root "/passwd") (Str8 append "ann:" (Crypt sha512 "pw" "rounds=1000$saltsalt") "\n"))
    root))
(def %sw-q (fn (_ s) (Str8 append "'" s "'")))
; a loopback port nothing listens on: bound, read and let go
(def %sw-free-port
  (fn (_) (let ((l (Socket tcp-listen-on "127.0.0.1" 0))) (def p (Socket local-port l)) (Socket close l) p)))
; whether the server's log says it stopped: an x or engine error, or a line of its own
; other than a listener's; x's note that it is writing a state image is
; neither
(def %sw-failed?
  (fn (_ log)
    (if (not (eq? (File type log) 'file)) #f
      (List any?
        (fn (_ l)
          (match
            ((Str8 starts? "Error" l) #t)
            ((Str8 starts? "*** ERROR" l) #t)
            ((Str8 starts? "mail-server: " l) (null? (Str8 index-of " on 127.0.0.1:" l)))
            (#t #f)))
        (Str8 split "\n" (File read-all log))))))
; wait for the server to take a connection on PORT, polling every 200 ms
(def %sw-wait
  (fn (self port log)
    (def fd (guard (_ -1) (Socket tcp-connect "127.0.0.1" port)))
    (if (< fd 0)
      (do (when (%sw-failed? log) (Err raise 'io (Str8 append "mail-server did not start: " (File read-all log))))
          (Sys usleep 200000)
          (Heap collect)
          (self port log))
      (Socket close fd))))
; The server for ROOT with the options ARGS, listening for each of
; PROTOCOLS, its option's name; CLIENT here with an alist (PROTOCOL . PORT);
; answers what CLIENT answered, or the error's label and text.
(def %sw-run
  (fn (_ root args protocols client)
    (def ports (List map (fn (_ p) (pair p (%sw-free-port))) protocols))
    (def log (Str8 append %sw-dir "/server.log"))
    (def cmd
      (Str8 join " "
        (List append
          (list "cd \"$(" (%sw-q %sw-x) "--share-dir)\" && exec env"
                (%sw-q (Str8 append "X_BUNDLE_DIR=" %sw-bundles)) (%sw-q %sw-x)
                "--allow-bundle-skew -l mail-server -- --host 127.0.0.1")
          (List map (fn (_ pp) (Str8 append "--" (first pp) " " (%number->str (rest pp)))) ports)
          args
          (list (%sw-q root) "2>" (%sw-q log)))))
    (Heap collect)
    (def pid (Sys fork))
    (when (= pid 0) (do (Sys setsid) (Sys exec "/bin/sh" (list "-c" cmd)) (Sys exit 127)))
    (def result
      (guard (e (list (Err label e) (Err text e)))
        (do (List for-each (fn (_ pp) (%sw-wait (rest pp) log)) ports)
            (client ports))))
    (Sys kill (- 0 pid) 15)
    (Sys wait pid)
    result))
(def %sw-port (fn (_ ports p) (rest (Assoc find p ports))))
(list (Str8 starts? "-----BEGIN" (File read-all %sw-pem-file)) (str? %sw-x) (str? %sw-mail))
```
---
    (#t #t #t)

## in the clear

### SMTP delivers to ann and refuses another recipient; POP3 then reads the message with its trace

```x
(import mail-server/serve server-trace server-deliver server-session server-accept server-start)
(def root (%sw-root))
(def r
  (%sw-run root (list "--auth-in-clear") (list "smtp" "pop3")
    (fn (_ ports)
      (def s (Smtp connect "127.0.0.1" (%sw-port ports "smtp")))
      (Smtp hello s "c.example")
      (def refused (Smtp send s "a@x" (list "ann@here" "zed@here") "Subject: hi\n\nbody\n"))
      (Smtp quit s)
      (def c (Pop3 connect "127.0.0.1" (%sw-port ports "pop3")))
      (Pop3 login c "ann" "pw")
      (def count (first (Pop3 stat c)))
      (def m (Message parse (Pop3 retr c 1)))
      (Pop3 quit c)
      (list (List map first refused) count (Message field m "subject") (Message field m "return-path")))))
(spec-rm root)
r
```
---
    (("zed@here") 1 "hi" "<a@x>")

## TLS

### submission: STARTTLS, then a login, then a message for ann

```x
(import mail-server/serve server-trace server-deliver server-session server-accept server-start)
(def root (%sw-root))
(def r
  (%sw-run root (list "--pem" (%sw-q %sw-pem-file)) (list "submission")
    (fn (_ ports)
      (def s (Smtp connect "127.0.0.1" (%sw-port ports "submission")))
      (Smtp hello s "c.example")
      (Smtp starttls s (list 'insecure))
      (Smtp auth s "ann" "pw")
      (def refused (Smtp send s "ann@here" (list "ann@here") "Subject: sent\n\nbody\n"))
      (Smtp quit s)
      (list refused (Smtp tls? s)))))
(def box (Str8 append root "/ann"))
(def m (Message parse (Maildir read box (list "INBOX") (first (Maildir messages box (list "INBOX"))))))
(spec-rm root)
(list r (Message field m "subject") (not (null? (Str8 index-of "with ESMTPSA;" (Message field m "received")))))
```
---
    ((() #t) "sent" #t)

### mail-client sends through submission: STARTTLS, the login, ann's copy without the Bcc, the sender's in Sent

```x
(import mail-client/send send-settings send!)
(import x/codec/xon)
(def root (%sw-root))
(def mine (spec-maildir))
(def r
  (%sw-run root (list "--pem" (%sw-q %sw-pem-file)) (list "submission")
    (fn (_ ports)
      (send! mine
        (send-settings
          (Xon parse
            (Str8 append "(from \"Ann <ann@here>\")\n(smtp (host \"127.0.0.1\") (port " (%number->str (%sw-port ports "submission"))
                         ") (insecure) (user \"ann\") (password-command \"printf pw\"))")))
        "To: Ann <ann@here>\nBcc: ann@here\nSubject: by mail-client\n\nbody\n"))))
(def box (Str8 append root "/ann"))
(def got (Message parse (Maildir read box (list "INBOX") (first (Maildir messages box (list "INBOX"))))))
(def kept (Message parse (Maildir read mine (list "Sent") (first (Maildir messages mine (list "Sent"))))))
(spec-rm root)
(spec-rm mine)
(list r (Message field got "subject") (Message field got "bcc") (Message field kept "bcc")
      (Str8 =? (Message field got "message-id") (Message field kept "message-id"))
      (not (null? (Str8 index-of "with ESMTPSA;" (Message field got "received")))))
```
---
    (() "by mail-client" () "ann@here" #t #t)

### POP3 under TLS from the start

```x
(import mail-server/serve server-trace server-deliver server-session server-accept server-start)
(def root (%sw-root))
(def r
  (%sw-run root (list "--pem" (%sw-q %sw-pem-file)) (list "tls-pop3")
    (fn (_ ports)
      (def c (Pop3 connect "127.0.0.1" (%sw-port ports "tls-pop3") (list 'tls) (list 'insecure)))
      (Pop3 login c "ann" "pw")
      (def r (list (Pop3 tls? c) (Pop3 stat c)))
      (Pop3 quit c)
      r)))
(spec-rm root)
r
```
---
    (#t (0 . 0))

## the end

### the key's directory and the library's link removed

```x
(Proc run! (list "/bin/sh" "-c" (Str8 append "rm -rf " %sw-dir)))
(File unlink (Str8 append %sw-bundles "/mail"))
(list (File exists? %sw-dir) (File exists? (Str8 append %sw-bundles "/mail")))
```
---
    (#f #f)
