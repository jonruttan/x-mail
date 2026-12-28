; # x-mail -- a mail client and a mail server on x-lang
;
; ## lib/mail-server/serve.x -- sessions, delivery, and the listeners
;
; @author [Jon Ruttan](jonruttan@gmail.com)
; @copyright 2026 Jon Ruttan
; @license MIT No Attribution (MIT-0)
;
; A configuration is an alist: (root . DIR), the users' Maildirs and passwd;
; (name . HOST), the name SMTP gives; (pem . TEXT), a key and its
; certificates, which turns on STARTTLS, STLS and TLS from the start; and
; ('auth-in-clear), logins offered with no TLS; (domains . NAMES), the mail
; domains this server is for; and ('relay), mail for other domains taken
; from users who logged in; (dkim . (SELECTOR . KEY)), the key relayed mail
; is signed with (mail/dkim), as X509 private-key reads it.
;
; With no domains, every address is local: its local part names a user, or
; it is refused.  With domains, an address with no @ or at one of them is
; local; any other is relayed, for a user who logged in and where ('relay)
; is set, and refused otherwise.  A user who logged in sends as an address
; at one of the domains whose local part is their name, and no other.
; Relayed mail goes into the queue (mail-server/queue), one entry a domain,
; and the sender (mail-server/relay) is woken to try it.
;
; A listener is (PROTOCOL . FD), FD listening: smtp and submission take
; messages, submission only after a login; imap and pop3 serve a user's
; Maildir after one; tls-imap and tls-pop3 are those under TLS from the
; first byte.
;
; Each listener's accept loop runs in a process of its own, and each
; connection in a process its loop forks and does not wait for: the child
; forks the session's process and exits at once, so the loop reaps the child
; and init reaps the session.
(module mail-server/serve)

(import x/core/doors char->int int+ int- int< int= str-byte-len str-byte-ref str-byte-sub)
(import x/type/assoc)
(import x/sys/posix)
(import x/sys/socket)
(import x/net/tls13)
(import mail/maildir)
(import mail/wire)
(import mail/smtp)
(import mail/imap)
(import mail/pop3)
(import mail/message)
(import mail/dkim)
(import mail-server/users users-check users-store users-local)
(import mail-server/date server-date)
(import mail-server/queue queue-add! queue-wake!)

(def %opt (fn (_ key cfg) (let ((p (Assoc find key cfg))) (if (null? p) () (rest p)))))

(def %flag? (fn (_ key cfg) (List any? (fn (_ o) (if (pair? o) (eq? (first o) key) #f)) cfg)))

(def %say (fn (_ text) (Sys fd-write 2 (Str8 append "mail-server: " text "\n"))))

(def %err-text (fn (_ e) (match ((Err err? e) (Err text e)) ((str? e) e) (#t "error"))))

; --- delivery

; The Received field (RFC 5321 4.4): the client's hello name and address,
; this server's name, the protocol as RFC 3848 names it -- ESMTP, S under
; TLS, A after a login -- and the time.
(def server-received
  (fn (_ info peer name secs)
    (def tls? (%opt (lit tls) info))
    (def user (%opt (lit user) info))
    (def with (Str8 append "ESMTP" (if tls? "S" "") (if (null? user) "" "A")))
    (Str8 str "Received: from " (%opt (lit hello) info)
              (if (null? peer) "" (Str8 str " ([" (first peer) "])"))
              "\n\tby " name " with " with "; " (server-date secs) "\n")))

; The trace fields final delivery puts first: Return-Path with the sender,
; then Received.
(def server-trace
  (fn (_ from info peer name secs)
    (Str8 append "Return-Path: <" from ">\n" (server-received info peer name secs))))

; --- local and remote

; The domain of ADDRESS, after its last @, or nil where it has none.
(def server-domain
  (fn (_ address)
    (let go ((i (int- (str-byte-len address) 1)))
      (match
        ((int< i 0) ())
        ((int= (char->int (str-byte-ref address i)) 64) (str-byte-sub address (int+ i 1) (int- (str-byte-len address) (int+ i 1))))
        (#t (go (int- i 1)))))))

(def %ours? (fn (_ cfg domain) (List any? (fn (_ d) (Str8 ci=? d domain)) (%opt (lit domains) cfg))))

; Whether ADDRESS is for this server: always with no domains, else when it
; has no @ or its domain is one of them, case ignored.
(def server-local?
  (fn (_ cfg address)
    (if (null? (%opt (lit domains) cfg)) #t
      (let ((d (server-domain address))) (if (null? d) #t (%ours? cfg d))))))

; Whether the user who logged in, USER, may send as FROM: an address at one
; of the domains whose local part is USER.
(def server-sender?
  (fn (_ cfg from user)
    (def d (server-domain from))
    (if (null? d) #f
      (if (%ours? cfg d)
        (str=? (str-byte-sub from 0 (int- (str-byte-len from) (int+ (str-byte-len d) 1))) user)
        #f))))

; Whether to take the recipient ADDRESS, for the user who logged in, USER.
(def server-recipient?
  (fn (_ cfg address user)
    (if (server-local? cfg address)
      (not (null? (users-local (%opt (lit root) cfg) address)))
      (if (%flag? (lit relay) cfg) (not (null? user)) #f))))

; --- delivery

; The recipients at each domain, each (DOMAIN ADDRESS ...), the domains
; in lower case and in the order they first came.
(def %by-domain
  (fn (_ addresses)
    (List reverse
      (List fold
        (fn (_ acc a)
          (def d (Str8 downcase (server-domain a)))
          (if (List any? (fn (_ g) (str=? (first g) d)) acc)
            (List map (fn (_ g) (if (str=? (first g) d) (List append g (list a)) g)) acc)
            (pair (list d a) acc)))
        () addresses))))

; --- signing

; The domain mail is signed for: the From field's domain where it is one of
; ours, so that DMARC finds the two aligned (RFC 7489 3.1.1), else the
; envelope sender's where that is ours; nil for neither.  A header that does
; not parse has no From.
(def server-dkim-domain
  (fn (_ cfg from text)
    (def header
      (guard (e (if (if (Err err? e) (eq? (Err label e) (lit value)) #f) () (error e)))
        (let ((v (Message field (Message parse text) "From")))
          (if (null? v) () (Message addresses v)))))
    (def d (if (null? header) () (server-domain (rest (first header)))))
    (match ((if (null? d) #f (%ours? cfg d)) (Str8 downcase d))
           ((let ((e (server-domain from))) (if (null? e) #f (%ours? cfg e))) (Str8 downcase (server-domain from)))
           (#t ()))))

; The DKIM-Signature field for relayed mail, LF line ends, or "" where there
; is no key, no domain to sign for, or a header the signer cannot read.
(def server-sign
  (fn (_ cfg from text)
    (def dkim (%opt (lit dkim) cfg))
    (def domain (if (null? dkim) () (server-dkim-domain cfg from text)))
    (if (null? domain) ""
      (guard (e (if (if (Err err? e) (eq? (Err label e) (lit value)) #f) "" (error e)))
        (Str8 replace "\r\n" "\n"
          (Dkim sign text (list (pair (lit domain) domain) (pair (lit selector) (first dkim)) (pair (lit key) (rest dkim)))))))))

; Each local recipient's copy, the trace first and the line ends LF, into
; the INBOX of the user the address is for; the others into the queue, one
; entry a domain, signed once where there is a key, and the sender woken.
(def server-deliver
  (fn (_ cfg peer)
    (fn (_ from recipients text info)
      (def root (%opt (lit root) cfg))
      (def now (Sys now))
      (def received (server-received info peer (%opt (lit name) cfg) now))
      (def body (Str8 replace "\r\n" "\n" text))
      (def local (List filter (fn (_ a) (server-local? cfg a)) recipients))
      (def remote (List filter (fn (_ a) (not (server-local? cfg a))) recipients))
      (def signature (if (null? remote) "" (server-sign cfg from body)))
      (List for-each
        (fn (_ address)
          (let ((user (users-local root address)))
            (when (null? user) (Err raise (lit value) "mail-server: no such user" address))
            (Maildir deliver (users-store root user) (list "INBOX")
              (Str8 append "Return-Path: <" from ">\n" received body))))
        local)
      (List for-each
        (fn (_ group)
          (queue-add! root
            (list (pair (lit from) from) (pair (lit user) (%opt (lit user) info)) (pair (lit domain) (first group))
                  (pair (lit to) (rest group)) (pair (lit first) now) (pair (lit next) now) (pair (lit tries) 0))
            (Str8 append received signature body)))
        (%by-domain remote))
      (unless (null? remote) (queue-wake! root)))))

; --- sessions

(def %clear (fn (_ cfg) (if (%flag? (lit auth-in-clear) cfg) (list (list (lit auth-in-clear))) ())))

(def %pem (fn (_ cfg) (let ((p (%opt (lit pem) cfg))) (if (null? p) () (list (pair (lit pem) p))))))

; The options an IMAP or POP3 session takes: the logins and the Maildirs.
(def %box-opts
  (fn (_ cfg)
    (def root (%opt (lit root) cfg))
    (List append
      (list (pair (lit auth) (fn (_ user password) (users-check root user password)))
            (pair (lit store) (fn (_ user) (users-store root user))))
      (%pem cfg) (%clear cfg))))

; The options an SMTP session takes; SUBMIT? asks for a login before MAIL.
(def %smtp-opts
  (fn (_ cfg peer submit?)
    (def root (%opt (lit root) cfg))
    (List append
      (list (pair (lit name) (%opt (lit name) cfg))
            (pair (lit deliver) (server-deliver cfg peer))
            (pair (lit rcpt) (fn (_ address user) (server-recipient? cfg address user)))
            (pair (lit auth) (fn (_ user password) (users-check root user password))))
      ; a sender from anywhere where no one logged in; a user's own address
      ; where one did
      (if (null? (%opt (lit domains) cfg)) ()
        (list (pair (lit mail) (fn (_ from user) (if (null? user) #t (server-sender? cfg from user))))))
      (%pem cfg) (%clear cfg)
      (if submit? (list (list (lit require-auth))) ()))))

; One session of PROTOCOL on the wire W, from PEER, (QUAD . PORT) or nil.
(def server-session
  (fn (_ protocol w cfg peer)
    (def tls! (fn (_) (Wire tls-accept w (%opt (lit pem) cfg))))
    (match
      ((eq? protocol (lit smtp)) (Smtp serve w (%smtp-opts cfg peer #f)))
      ((eq? protocol (lit submission)) (Smtp serve w (%smtp-opts cfg peer #t)))
      ((eq? protocol (lit imap)) (Imap serve w (%box-opts cfg)))
      ((eq? protocol (lit pop3)) (Pop3 serve w (%box-opts cfg)))
      ((eq? protocol (lit tls-imap)) (do (tls!) (Imap serve w (%box-opts cfg))))
      ((eq? protocol (lit tls-pop3)) (do (tls!) (Pop3 serve w (%box-opts cfg))))
      (#t (Err raise (lit value) "mail-server: no such protocol" protocol)))))

; The session on the accepted FD, its failure said on standard error, the
; connection closed after.
(def %connection
  (fn (_ protocol fd cfg)
    (def peer (guard (_ ()) (Socket peer fd)))
    (def w (Wire socket fd))
    (guard (e (%say (Str8 str protocol ": " (%err-text e))))
      (server-session protocol w cfg peer))
    (guard (_ ()) (Wire close w))))

; --- listeners

; Accept on the listener to the end of the process: each connection's
; session in a process of its own.
(def server-accept
  (fn (_ protocol l cfg)
    (let go ()
      (def fd (guard (e (do (%say (Str8 str protocol ": accept: " (%err-text e))) -1)) (Socket accept l)))
      (unless (int< fd 0)
        (do (def pid (Sys fork))
            (when (int= pid 0)
              (do (Socket close l)
                  (when (int= (Sys fork) 0)
                    (do (%connection protocol fd cfg) (Sys exit 0)))
                  (Sys exit 0)))
            (Socket close fd)
            (when (int< 0 pid) (Sys wait pid))))
      ; x collects only when asked: each connection's garbage goes here
      (Heap collect)
      (go))))

; Run every listener, each (PROTOCOL . FD), in a process of its own; answers
; once they have all ended.
(def server-start
  (fn (_ cfg listeners)
    (unless (null? (%opt (lit pem) cfg)) (Tls13 ready!))
    (def pids
      (List map
        (fn (_ lr)
          (def pid (Sys fork))
          (when (int= pid 0) (do (server-accept (first lr) (rest lr) cfg) (Sys exit 0)))
          (Socket close (rest lr))
          pid)
        listeners))
    (List for-each (fn (_ pid) (when (int< 0 pid) (Sys wait pid))) pids)
    0))

(provide mail-server/serve server-received server-trace server-domain server-local? server-sender? server-recipient? server-dkim-domain server-sign
         server-deliver server-session server-accept server-start)
