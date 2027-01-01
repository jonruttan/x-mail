; # x-mail -- a mail client on x-lang
;
; ## lib/mail-client/send.x -- sending a message, and keeping a copy
;
; @author [Jon Ruttan](jonruttan@gmail.com)
; @copyright 2026 Jon Ruttan
; @license MIT No Attribution (MIT-0)
;
; A message goes to one submission server (RFC 6409), named in the
; settings, never straight to the recipients' exchangers.  The settings are
; xon forms:
;
;   (from "Ann <ann@example.org>")
;   (smtp (host "mail.example.org") (port 587) (tls starttls) (user "ann")
;         (password-command "pass show mail"))
;
; tls is starttls (the default, port 587), implicit (TLS from the start,
; port 465) or none.  none, and (insecure), which skips the check of the
; server's certificate, are taken only for a server on this machine.  The
; password is never in the settings: password-command's output, its line
; end taken off, else asked for on the terminal.
;
; Before it goes, the message gets a Date and a Message-ID where it has
; none, and the settings' From where it has none.  Its recipients are its
; To, Cc and Bcc, and its Bcc is taken out of what the server is sent
; (RFC 5322 3.6.3).  The copy kept in the Sent folder, marked seen, is the
; message as sent with its Bcc left in, so the sender can see who had it.
(module mail-client/send)

(import x/core/doors int+ int- int< int= str-byte-len str-make)
(import x/type/assoc)
(import x/sys/posix)
(import x/sys/date)
(import x/sys/file)
(import x/sys/proc)
(import x/num/random)
(import x/codec/xon)
(import x/repl/term)
(import mail/message)
(import mail/smtp)
(import mail/maildir)

(def %fail (fn (_ what) (Err raise (lit io) what ())))

(def %opt (fn (_ key alist) (let ((p (Assoc find key alist))) (if (null? p) () (rest p)))))

(def %env (fn (_ name) (guard (_ ()) (let ((v (Sys getenv name))) (if (if (str? v) (not (str=? v "")) #f) v ())))))

; --- the settings ---

; The settings file: $XDG_CONFIG_HOME/mail-client/config.xon, else
; ~/.config/mail-client/config.xon.
(def send-config-path
  (fn (_)
    (match
      ((not (null? (%env "XDG_CONFIG_HOME"))) (Str8 append (%env "XDG_CONFIG_HOME") "/mail-client/config.xon"))
      ((not (null? (%env "HOME"))) (Str8 append (%env "HOME") "/.config/mail-client/config.xon"))
      (#t ".config/mail-client/config.xon"))))

; Xon FORMS as an alist, each (NAME . VALUE), NAME a symbol.  A form's
; value is its one argument, #t for a bare flag such as (insecure), and its
; forms as settings of their own where it has forms.
(def send-settings
  (fn (self forms)
    (List map
      (fn (_ f)
        (match
          ((not (pair? f)) (pair f #t))
          ((null? (rest f)) (pair (first f) #t))
          ((pair? (first (rest f))) (pair (first f) (self (rest f))))
          (#t (pair (first f) (first (rest f))))))
      forms)))

; The settings in the file at PATH; raises 'io where it cannot be read.
(def send-config
  (fn (_ path)
    (unless (eq? (guard (_ ()) (File type path)) (lit file))
      (%fail (Str8 append "no settings at " path)))
    (send-settings (Xon parse (File read-all path)))))

; Whether HOST is this machine.
(def send-local?
  (fn (_ host) (List any? (fn (_ h) (Str8 =? h host)) (list "localhost" "127.0.0.1" "::1"))))

; The submission server: (HOST PORT TLS USER INSECURE), TLS one of 'starttls,
; 'implicit and 'none, USER nil where no login is asked for.  A setting
; that is not one of these, or none or insecure for a server elsewhere,
; raises 'io.
(def send-server
  (fn (_ cfg)
    (def smtp (%opt (lit smtp) cfg))
    (when (null? smtp) (%fail "no (smtp ...) in the settings"))
    (def host (%opt (lit host) smtp))
    (unless (str? host) (%fail "no (host ...) in (smtp ...)"))
    (def tls (let ((t (%opt (lit tls) smtp))) (if (null? t) (lit starttls) t)))
    (unless (List any? (fn (_ k) (eq? k tls)) (list (lit starttls) (lit implicit) (lit none)))
      (%fail "(tls ...) is starttls, implicit or none"))
    (def insecure (not (null? (%opt (lit insecure) smtp))))
    (when (if (eq? tls (lit none)) (not (send-local? host)) #f)
      (%fail (Str8 append "(tls none) is for a server on this machine, not " host)))
    (when (if insecure (not (send-local? host)) #f)
      (%fail (Str8 append "(insecure) is for a server on this machine, not " host)))
    (def port (let ((p (%opt (lit port) smtp))) (if (null? p) (if (eq? tls (lit implicit)) 465 587) p)))
    (unless (Num int? port) (%fail "(port ...) is a number"))
    (list host port tls (%opt (lit user) smtp) insecure)))

; --- the password ---

; Bytes from FD up to a line end, as text; nil at the end of the input.
(def %read-line
  (fn (_ fd)
    (def buf (str-make 1))
    (let go ((acc ()))
      (if (int< (File read fd buf 1) 1)
        (if (null? acc) () (Str8 join "" (List reverse acc)))
        (if (if (Str8 =? buf "\r") #t (Str8 =? buf "\n"))
          (Str8 join "" (List reverse acc))
          (go (pair (Str8 sub 0 1 buf) acc)))))))

; The password asked for on the terminal, not echoed.
(def %ask-password
  (fn (_ user host)
    (def fd (File open "/dev/tty" (lit rdwr)))
    (when (int< fd 0) (%fail "no terminal to ask for the password on: set (password-command ...)"))
    (Sys fd-write fd (Str8 append "Password for " user " at " host ": "))
    (def token (Term raw! fd))
    (def line (guard (e (do (Term restore! fd token) (File close fd) (error e))) (%read-line fd)))
    (Term restore! fd token)
    (Sys fd-write fd "\n")
    (File close fd)
    (if (null? line) (%fail "no password given") line)))

; TEXT less one line end at its end.
(def %chomp
  (fn (_ text)
    (match
      ((Str8 ends? "\r\n" text) (Str8 sub 0 (int- (str-byte-len text) 2) text))
      ((Str8 ends? "\n" text) (Str8 sub 0 (int- (str-byte-len text) 1) text))
      (#t text))))

; Whether sending with CFG asks for a password on the terminal.
(def send-asks?
  (fn (_ cfg)
    (def smtp (%opt (lit smtp) cfg))
    (if (null? (%opt (lit user) smtp)) #f (null? (%opt (lit password-command) smtp)))))

; The password: password-command's output, else the terminal's answer.
(def send-password
  (fn (_ cfg user host)
    (def command (%opt (lit password-command) (%opt (lit smtp) cfg)))
    (if (null? command)
      (%ask-password user host)
      (let ((r (Proc capture (list "/bin/sh" "-c" command))))
        (unless (int= (first r) 0)
          (%fail (Str8 append "password-command failed with status " (Str8 str (first r)))))
        (%chomp (rest r))))))

; --- the message ---

(def %two (fn (_ n) (if (int< n 10) (Str8 str "0" n) (Str8 str n))))

(def %nth (fn (self l i) (if (int= i 0) (first l) (self (rest l) (int- i 1)))))

; Seconds east of UTC as "+hhmm" or "-hhmm".
(def %zone
  (fn (_ off)
    (def a (if (int< off 0) (int- 0 off) off))
    (Str8 append (if (int< off 0) "-" "+") (%two (/ a 3600)) (%two (/ (% a 3600) 60)))))

; Unix seconds as an RFC 5322 3.3 date-time in local time:
; "Sun, 27 Dec 2026 14:05:00 -0500".
(def send-date
  (fn (_ secs)
    (def d (Date local secs))
    (def at (fn (_ k) (Assoc get k d)))
    (Str8 str (%nth (list "Sun" "Mon" "Tue" "Wed" "Thu" "Fri" "Sat") (at (lit wday))) ", "
              (%two (at (lit day))) " "
              (%nth (list "Jan" "Feb" "Mar" "Apr" "May" "Jun" "Jul" "Aug" "Sep" "Oct" "Nov" "Dec") (int- (at (lit month)) 1)) " "
              (at (lit year)) " "
              (%two (at (lit hour))) ":" (%two (at (lit minute))) ":" (%two (at (lit second))) " "
              (%zone (at (lit offset))))))

; The part of ADDRESS after its last @, else ADDRESS.
(def %domain
  (fn (_ address)
    (let go ((i (int- (str-byte-len address) 1)))
      (match
        ((int< i 0) address)
        ((Str8 =? (Str8 sub i 1 address) "@") (Str8 sub (int+ i 1) (int- (int- (str-byte-len address) i) 1) address))
        (#t (go (int- i 1)))))))

; A Message-ID (RFC 5322 3.6.4) for a message from ADDRESS: the time, a
; random number from the kernel's generator, and ADDRESS's domain.
(def send-message-id
  (fn (_ secs address)
    (Str8 append "<" (Str8 str secs) "." (Str8 str ((Random hw) int 2147483647))
                 "." (Str8 str ((Random hw) int 2147483647)) "@" (%domain address) ">")))

; The addresses in every NAME field of M.
(def %addresses
  (fn (_ m names)
    (List flat-map
      (fn (_ name) (List flat-map (fn (_ v) (List map rest (Message addresses v))) (Message values m name)))
      names)))

; Each of L once, in the order first seen.
(def %once
  (fn (_ l)
    (List reverse
      (List fold (fn (_ acc x) (if (List any? (fn (_ y) (Str8 =? x y)) acc) acc (pair x acc))) () l))))

; Who the message TEXT goes to: the addresses in its To, Cc and Bcc, each once.
(def send-recipients
  (fn (_ text) (%once (%addresses (Message parse text) (list "To" "Cc" "Bcc")))))

; What sending TEXT takes: (FROM RECIPIENTS SENT COPY), FROM the envelope
; sender, SENT the message the server is given and COPY the one kept, both
; with the fields filled in, SENT without its Bcc.  SECS is the time it
; goes.  A message with no From where the settings give none, or with no
; recipients, raises 'io.
(def send-prepare
  (fn (_ text cfg secs)
    (def m0 (Message parse text))
    (def m1 (if (null? (Message field m0 "From"))
              (let ((from (%opt (lit from) cfg)))
                (if (str? from) (Message add m0 "From" from) (%fail "no From in the message, and no (from ...) in the settings")))
              m0))
    (def senders (%addresses m1 (list "From")))
    (when (null? senders) (%fail "no address in the From field"))
    (def from (first senders))
    (def m2 (if (null? (Message field m1 "Date")) (Message add m1 "Date" (send-date secs)) m1))
    (def m3 (if (null? (Message field m2 "Message-ID")) (Message add m2 "Message-ID" (send-message-id secs from)) m2))
    (def recipients (%once (%addresses m3 (list "To" "Cc" "Bcc"))))
    (when (null? recipients) (%fail "no recipients: no address in To, Cc or Bcc"))
    (list from recipients (Message write (Message remove m3 "Bcc")) (Message write m3))))

; --- sending ---

; Send PREPARED (from send-prepare) over the client session S: hello,
; STARTTLS when TLS asks for it, the login when a user is set, the message,
; then quit.  Answers the recipients refused, each (ADDRESS . REPLY).  A
; failure raises 'io, the session given back closed.
(def send-over
  (fn (_ s server cfg prepared hostname)
    (def host (first server))
    (def tls (first (rest (rest server))))
    (def user (first (rest (rest (rest server)))))
    (def tls-opt (if (first (rest (rest (rest (rest server))))) (list (lit insecure)) (pair (lit host) host)))
    (guard (e (do (guard (_ ()) (Smtp quit s)) (error e)))
      (do
        (Smtp hello s hostname)
        (when (eq? tls (lit starttls))
          ; (Smtp extension) answers STARTTLS's parameters, which are none
          ; whether it is offered or not: the keyword is looked for instead.
          (do (unless (List any? (fn (_ x) (Str8 =? (first x) "STARTTLS")) (Smtp extensions s))
                (%fail (Str8 append host " does not offer STARTTLS: (tls none) is for a server on this machine")))
              (Smtp starttls s tls-opt)))
        (unless (null? user) (Smtp auth s user (send-password cfg user host)))
        (def refused (Smtp send s (first prepared) (first (rest prepared)) (first (rest (rest prepared)))))
        (Smtp quit s)
        refused))))

; A client session to SERVER, under TLS from the start where it asks.
(def send-connect
  (fn (_ server)
    (def host (first server))
    (def port (first (rest server)))
    (if (eq? (first (rest (rest server))) (lit implicit))
      (Smtp connect host port (list (lit tls))
        (if (first (rest (rest (rest (rest server))))) (list (lit insecure)) (pair (lit host) host)))
      (Smtp connect host port))))

; Keep COPY in ROOT's Sent folder, marked seen; answers the entry.
(def send-keep!
  (fn (_ root copy)
    (Maildir create! root (list "Sent"))
    (Maildir deliver root (list "Sent") copy (list (lit seen)))))

; Send TEXT with the settings CFG.  Answers (REFUSED . COPY): the recipients
; refused, each (ADDRESS . REPLY), and the message to keep.  A raise means it
; did not go, so a copy that cannot be kept is the caller's to report.
(def send-go!
  (fn (_ cfg text)
    (def server (send-server cfg))
    (def prepared (send-prepare text cfg (Sys now)))
    (pair (send-over (send-connect server) server cfg prepared (Sys gethostname))
          (first (rest (rest (rest prepared)))))))

; Send TEXT with the settings CFG and keep a copy under ROOT.  Answers the
; recipients refused; a failure to send raises 'io and keeps nothing.
(def send!
  (fn (_ root cfg text)
    (def sent (send-go! cfg text))
    (send-keep! root (rest sent))
    (first sent)))

(provide mail-client/send send-go! send-recipients send-asks? send-config-path send-config send-settings send-local? send-server send-password
         send-date send-message-id send-prepare send-over send-connect send-keep! send!)
