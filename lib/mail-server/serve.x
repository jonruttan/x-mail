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
; ('auth-in-clear), logins offered with no TLS.
;
; A listener is (PROTOCOL . FD), FD listening: smtp and submission take
; messages for users under ROOT, submission only after a login; imap and pop3
; serve a user's Maildir after one; tls-imap and tls-pop3 are those under TLS
; from the first byte.  There is no relay: a recipient is a local user or is
; refused.
;
; Each listener's accept loop runs in a process of its own, and each
; connection in a process its loop forks and does not wait for: the child
; forks the session's process and exits at once, so the loop reaps the child
; and init reaps the session.
(module mail-server/serve)

(import x/core/doors char->int int+ int- int< int= str-byte-len str-byte-sub)
(import x/type/assoc)
(import x/sys/posix)
(import x/sys/socket)
(import x/sys/date)
(import x/net/tls13)
(import mail/maildir)
(import mail/wire)
(import mail/smtp)
(import mail/imap)
(import mail/pop3)
(import mail-server/users users-check users-store users-local)

(def %opt (fn (_ key cfg) (let ((p (Assoc find key cfg))) (if (null? p) () (rest p)))))

(def %flag? (fn (_ key cfg) (List any? (fn (_ o) (if (pair? o) (eq? (first o) key) #f)) cfg)))

(def %say (fn (_ text) (Sys fd-write 2 (Str8 append "mail-server: " text "\n"))))

(def %err-text (fn (_ e) (match ((Err err? e) (Err text e)) ((str? e) e) (#t "error"))))

; --- delivery

(def %two (fn (_ n) (if (int< n 10) (Str8 str "0" n) (Str8 str n))))

(def %nth (fn (_ l i) (if (int= i 0) (first l) (%nth (rest l) (int- i 1)))))

; Unix seconds as an RFC 5322 3.3 date-time in UTC: "Wed, 02 Dec 2026
; 10:00:00 +0000".
(def server-date
  (fn (_ secs)
    (def d (Date from-unix secs))
    (def at (fn (_ k) (Assoc get k d)))
    (Str8 str (%nth (list "Sun" "Mon" "Tue" "Wed" "Thu" "Fri" "Sat") (at (lit wday))) ", "
              (%two (at (lit day))) " "
              (%nth (list "Jan" "Feb" "Mar" "Apr" "May" "Jun" "Jul" "Aug" "Sep" "Oct" "Nov" "Dec") (int- (at (lit month)) 1)) " "
              (at (lit year)) " "
              (%two (at (lit hour))) ":" (%two (at (lit minute))) ":" (%two (at (lit second))) " +0000")))

; The trace fields delivery puts first (RFC 5321 4.4): Return-Path with the
; sender, and Received with the client's hello name and address, this
; server's name, the protocol as RFC 3848 names it -- ESMTP, S under TLS, A
; after a login -- and the time.
(def server-trace
  (fn (_ from info peer name secs)
    (def tls? (%opt (lit tls) info))
    (def user (%opt (lit user) info))
    (def with (Str8 append "ESMTP" (if tls? "S" "") (if (null? user) "" "A")))
    (Str8 str "Return-Path: <" from ">\n"
              "Received: from " (%opt (lit hello) info)
              (if (null? peer) "" (Str8 str " ([" (first peer) "])"))
              "\n\tby " name " with " with "; " (server-date secs) "\n")))

; Each recipient's copy, the trace first and the line ends LF, into the INBOX
; of the user the address is for.
(def server-deliver
  (fn (_ cfg peer)
    (fn (_ from recipients text info)
      (def root (%opt (lit root) cfg))
      (def message
        (Str8 append (server-trace from info peer (%opt (lit name) cfg) (Sys now))
                     (Str8 replace "\r\n" "\n" text)))
      (List for-each
        (fn (_ address)
          (let ((user (users-local root address)))
            (when (null? user) (Err raise (lit value) "mail-server: no such user" address))
            (Maildir deliver (users-store root user) (list "INBOX") message)))
        recipients))))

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
            (pair (lit rcpt) (fn (_ address user) (not (null? (users-local root address)))))
            (pair (lit auth) (fn (_ user password) (users-check root user password))))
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

(provide mail-server/serve server-date server-trace server-deliver server-session server-accept server-start)
