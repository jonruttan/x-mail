; # x-mail -- a mail client and a mail server on x-lang
;
; ## lib/mail-server/relay.x -- sending queued mail to other servers
;
; @author [Jon Ruttan](jonruttan@gmail.com)
; @copyright 2026 Jon Ruttan
; @license MIT No Attribution (MIT-0)
;
; An entry goes to its domain's mail exchangers from the lowest preference,
; or to the domain itself where it names none (RFC 5321 5.1); a null MX
; (RFC 7505) refuses all mail.  Each exchanger's IPv4 addresses are tried in
; turn until one takes the transaction.  STARTTLS is used whenever it is
; offered, without checking the certificate, as RFC 7435 has it for mail
; between servers; where the handshake fails, the address is tried again
; without it.
;
; A 5yz reply fails the recipients it is for; a 4yz reply, or no answer,
; leaves them for later.  RFC 5321 4.5.4.1 asks a sender to wait at least 30
; minutes between tries and to give up after at least 4-5 days: an entry
; waits 30 minutes and is given up after 5 days.  The user who sent the
; message gets a notice of each failure in their INBOX, as RFC 3464 has one;
; no mail goes out for it.
;
; A configuration is mail-server/serve's, with (dns . OPTS), what Dns ask
; takes in place of resolv.conf's, and (smtp-port . N), the port other
; servers listen on (25).
(module mail-server/relay)

(import x/core/doors int+ int- int< int= str-byte-len str-byte-ref str-byte-sub char->int)
(import x/type/assoc)
(import x/sys/posix)
(import x/sys/file)
(import x/sys/socket)
(import x/net/dns)
(import mail/wire)
(import mail/smtp)
(import mail/maildir)
(import mail-server/date server-date)
(import mail-server/users users-store)
(import mail-server/queue queue-envelope queue-message queue-waiting queue-claim! queue-done! queue-again!
        queue-ready! queue-recover! queue-dir queue-wake-path)

(def %opt (fn (_ key cfg) (let ((p (Assoc find key cfg))) (if (null? p) () (rest p)))))

(def %err-text (fn (_ e) (match ((Err err? e) (Err text e)) ((str? e) e) (#t "error"))))

(def %err-data (fn (_ e) (if (Err err? e) (e data) ())))

; RFC 5321 4.5.4.1: at least 30 minutes between tries, and a give-up time
; of at least 4-5 days.
(def relay-retry 1800)
(def relay-give-up 432000)

; How often the queue is looked at for entries whose time has come.  A new
; entry is tried as soon as it is queued; this paces the tries after a
; failure.  Postfix's queue_run_delay defaults to the same 300 seconds
; (postconf(5)).
(def relay-scan 300)

(def %dns (fn (_ cfg) (%opt (lit dns) cfg)))

(def %ask-mx (fn (_ domain dns) (if (null? dns) (Dns mx domain) (Dns mx domain dns))))

(def %ask-a (fn (_ host dns) (if (null? dns) (Dns lookup host (lit a)) (Dns lookup host (lit a) dns))))

; The hosts to try for DOMAIN in order, or 'null where a null MX says it
; takes no mail.  A failure to ask raises, as Dns does.
(def relay-hosts
  (fn (_ domain cfg)
    (def mx (%ask-mx domain (%dns cfg)))
    (match
      ((null? mx) (list domain))
      ((if (null? (rest mx)) (str=? (rest (first mx)) ".") #f) (lit null))
      (#t (List map rest mx)))))

; --- one try

; Whether REPLY is a 5yz, a refusal for good.
(def %permanent? (fn (_ reply) (int= (int- (first reply) (% (first reply) 100)) 500)))

(def %reply-text
  (fn (_ reply) (Str8 append (Str8 str (first reply)) " " (Str8 join " " (rest reply)))))

; A refusal of one recipient by REPLY: (ADDRESS . TEXT) in FAILED where it
; is a 5yz, else ADDRESS in PENDING.  STATE is (FAILED PENDING LAST).
(def %refused
  (fn (_ state address reply)
    (if (%permanent? reply)
      (list (pair (pair address (%reply-text reply)) (first state)) (first (rest state)) (%reply-text reply))
      (list (first state) (pair address (first (rest state))) (%reply-text reply)))))

; One SMTP transaction with the server at QUAD.  Answers (DONE . STATE):
; DONE #t where the server answered for every recipient, STATE as for
; %refused, the recipients it took left out of both.
(def %relay-session
  (fn (_ cfg quad from recipients message tls?)
    (def s (Smtp connect quad (let ((p (%opt (lit smtp-port) cfg))) (if (null? p) 25 p))))
    (def r
      (guard (e (list (lit raised) e))
        (do
          (Smtp hello s (%opt (lit name) cfg))
          (when (if tls? (List any? (fn (_ e) (Str8 ci=? (first e) "STARTTLS")) (Smtp extensions s)) #f)
            (guard (e (do (guard (_ ()) (Wire close (Smtp wire s))) (Err raise (lit tls) (%err-text e) ())))
              (Smtp starttls s (list (lit insecure)))))
          (list (lit sent) (Smtp send s from recipients message)))))
    (guard (_ ()) (Smtp quit s))
    (def data (if (eq? (first r) (lit raised)) (%err-data (first (rest r))) ()))
    (match
      ((eq? (first r) (lit sent))
        (pair #t (List fold (fn (_ st x) (%refused st (first x) (rest x))) (list () () ()) (first (rest r)))))
      ((if (Err err? (first (rest r))) (eq? (Err label (first (rest r))) (lit tls)) #f)
        (Err raise (lit tls) (%err-text (first (rest r))) ()))
      ; a refusal of MAIL, DATA or the message: every recipient alike
      ((if (pair? data) (number? (first data)) #f)
        (if (%permanent? data)
          (pair #t (list (List map (fn (_ a) (pair a (%reply-text data))) recipients) () (%reply-text data)))
          (pair #f (list () recipients (%reply-text data)))))
      ; no recipient taken: each refusal as it came
      ((pair? data)
        (pair #t (List fold (fn (_ st x) (%refused st (first x) (rest x))) (list () () ()) data)))
      (#t (pair #f (list () recipients (%err-text (first (rest r)))))))))

; A session with QUAD, again without TLS where the handshake failed.
(def %try-quad
  (fn (_ cfg quad from recipients message)
    (guard (e (if (if (Err err? e) (eq? (Err label e) (lit tls)) #f)
                (%relay-session cfg quad from recipients message #f)
                (pair #f (list () recipients (Str8 append quad ": " (%err-text e))))))
      (%relay-session cfg quad from recipients message #t))))

; One try at the entry's recipients: (FAILED PENDING LAST), FAILED each
; (ADDRESS . TEXT), PENDING the addresses left for later, LAST the latest
; reply or failure as text.
(def relay-try
  (fn (_ cfg env message)
    (def recipients (Assoc get (lit to) env))
    (def from (Assoc get (lit from) env))
    (def domain (Assoc get (lit domain) env))
    (def hosts (guard (e (pair (lit failed) (%err-text e))) (relay-hosts domain cfg)))
    (def every (fn (_ text) (List map (fn (_ a) (pair a text)) recipients)))
    (match
      ((eq? hosts (lit null)) (list (every "5.1.10 the domain takes no mail (a null MX, RFC 7505)") () ""))
      ((if (pair? hosts) (eq? (first hosts) (lit failed)) #f) (list () recipients (rest hosts)))
      (#t
        (let go ((hs hosts) (last "no address for any mail exchanger") (any? #f))
          (if (null? hs)
            (if any? (list () recipients last)
              (list (every (Str8 append "5.4.4 no mail exchanger for " domain " has an address")) () last))
            (let ((quads (guard (e (pair (lit failed) (%err-text e))) (%ask-a (first hs) (%dns cfg)))))
              (if (if (pair? quads) (eq? (first quads) (lit failed)) #f)
                (go (rest hs) (rest quads) #t)
                (let each ((qs quads) (last last) (any? (if any? #t (not (null? quads)))))
                  (if (null? qs) (go (rest hs) last any?)
                    (let ((r (%try-quad cfg (first qs) from recipients message)))
                      (Heap collect)
                      (if (first r) (rest r)
                        (each (rest qs) (first (rest (rest (rest r)))) any?))))))))))))))

; --- failure notices

; A failure's text is a reply, "CODE X.Y.Z TEXT" or "CODE TEXT", or one of
; this server's own, "X.Y.Z TEXT".
(def %digits?
  (fn (_ s)
    (if (int= (str-byte-len s) 0) #f
      (let go ((i 0))
        (match
          ((int= i (str-byte-len s)) #t)
          ((let ((b (char->int (str-byte-ref s i)))) (if (int< b 48) #f (int< b 58))) (go (int+ i 1)))
          (#t #f))))))

(def %text-words (fn (_ text) (List filter (fn (_ w) (int< 0 (str-byte-len w))) (Str8 split " " text))))

; Whether WORD is an enhanced status code (RFC 3463): three runs of digits.
(def %status-code?
  (fn (_ word) (let ((parts (Str8 split "." word))) (if (int= (List length parts) 3) (List all? %digits? parts) #f))))

; Whether TEXT is a reply: led by a three-digit code.
(def %reply?
  (fn (_ text) (let ((w (%text-words text))) (if (null? w) #f (if (int= (str-byte-len (first w)) 3) (%digits? (first w)) #f)))))

; The enhanced status code of the failure TEXT: the one it carries, else
; the reply's class as C.0.0, else 5.0.0.
(def %status
  (fn (_ text)
    (def w (%text-words text))
    (match
      ((null? w) "5.0.0")
      ((%status-code? (first w)) (first w))
      ((if (%reply? text) (if (null? (rest w)) #f (%status-code? (first (rest w)))) #f) (first (rest w)))
      ((%reply? text) (Str8 append (str-byte-sub (first w) 0 1) ".0.0"))
      (#t "5.0.0"))))

(def %headers
  (fn (_ message) (let ((at (Str8 index-of "\n\n" message))) (if (null? at) message (str-byte-sub message 0 (int+ at 1))))))

; The notice for FAILED, each (ADDRESS . TEXT), as RFC 3464 has one: a
; multipart/report with a note, the delivery status of each recipient, and
; the message's header.
(def relay-notice
  (fn (_ cfg env failed message now)
    (def name (%opt (lit name) cfg))
    (def boundary (Str8 str "x-mail-" now "-" (Sys getpid)))
    (def first-at (let ((f (Assoc find (lit first) env))) (if (null? f) now (rest f))))
    (Str8 str
      "Return-Path: <>\n"
      "From: Mail Delivery System <MAILER-DAEMON@" name ">\n"
      "To: <" (Assoc get (lit from) env) ">\n"
      "Subject: Undelivered Mail Returned to Sender\n"
      "Date: " (server-date now) "\n"
      "MIME-Version: 1.0\n"
      "Content-Type: multipart/report; report-type=delivery-status; boundary=\"" boundary "\"\n"
      "\n"
      "--" boundary "\n"
      "Content-Type: text/plain; charset=us-ascii\n"
      "\n"
      "The message could not be delivered to:\n"
      (Str8 join "" (List map (fn (_ f) (Str8 str "  " (first f) ": " (rest f) "\n")) failed))
      "\n--" boundary "\n"
      "Content-Type: message/delivery-status\n"
      "\n"
      "Reporting-MTA: dns; " name "\n"
      "Arrival-Date: " (server-date first-at) "\n"
      (Str8 join ""
        (List map
          (fn (_ f)
            (Str8 str "\nFinal-Recipient: rfc822; " (first f) "\n"
                      "Action: failed\n"
                      "Status: " (%status (rest f)) "\n"
                      (if (%reply? (rest f)) (Str8 str "Diagnostic-Code: smtp; " (rest f) "\n") "")))
          failed))
      "\n--" boundary "\n"
      "Content-Type: text/rfc822-headers\n"
      "\n"
      (%headers message)
      "\n--" boundary "--\n")))

; Write the notice into the INBOX of the user who sent the message.
(def %notify!
  (fn (_ cfg env failed message now)
    (def store (users-store (%opt (lit root) cfg) (Assoc get (lit user) env)))
    (unless (null? store)
      (Maildir deliver store (list "INBOX") (relay-notice cfg env failed message now)))))

; --- the queue

; Try the claimed entry at PATH, then remove it, or put it back with the
; recipients left for later.
(def relay-entry
  (fn (_ cfg path now)
    (def root (%opt (lit root) cfg))
    (def env (queue-envelope path))
    (if (null? env) (queue-done! path)
      (do
        (def message (queue-message path))
        (def r (relay-try cfg env message))
        (def first-at (let ((f (Assoc find (lit first) env))) (if (null? f) now (rest f))))
        (def expired? (int< (+ first-at relay-give-up) (int+ now 1)))
        (def failed
          (if expired?
            (List append (first r)
              (List map (fn (_ a) (pair a (Str8 append "4.4.7 gave up after 5 days: " (first (rest (rest r)))))) (first (rest r))))
            (first r)))
        (def pending (if expired? () (first (rest r))))
        (unless (null? failed) (%notify! cfg env failed message now))
        (if (null? pending) (queue-done! path)
          (queue-again! root path
            (Assoc put (lit last) (first (rest (rest r)))
              (Assoc put (lit tries) (int+ 1 (let ((t (Assoc find (lit tries) env))) (if (null? t) 0 (rest t))))
                (Assoc put (lit next) (+ now relay-retry)
                  (Assoc put (lit to) pending env))))))))))

; Claim the entry NAME and try it, where no other sender has it.
(def relay-name!
  (fn (_ cfg name)
    (def path (queue-claim! (%opt (lit root) cfg) name))
    (unless (null? path) (relay-entry cfg path (Sys now)))))

; One look at the queue: each entry whose time has come, tried.  Answers
; how many were tried.
(def relay-scan!
  (fn (_ cfg now)
    (def root (%opt (lit root) cfg))
    (let go ((l (queue-waiting root)) (n 0))
      (if (null? l) n
        (let ((env (queue-envelope (Str8 append (queue-dir root) "/new/" (first l)))))
          (def due? (if (null? env) #t (let ((t (Assoc find (lit next) env))) (if (null? t) #t (int< (rest t) (int+ now 1))))))
          (when due? (relay-name! cfg (first l)))
          ; x collects only when asked: each entry's garbage goes here
          (Heap collect)
          (go (rest l) (if due? (int+ n 1) n)))))))

; The wake socket, bound afresh, or nil where it cannot be: a root whose
; path leaves the address too long, say.
(def %wake-bind
  (fn (_ root)
    (def path (queue-wake-path root))
    (guard (_ ()) (File unlink path))
    (guard (_ ()) (Socket unix-dgram-bind path))))

; Wait until woken or relay-scan seconds pass; each datagram waiting is read.
(def %wait!
  (fn (_ fd)
    (if (null? fd) (Sys sleep relay-scan)
      (unless (null? (Sys poll (list (pair fd (list (lit in)))) (* 1000 relay-scan)))
        (let drain ()
          (Socket recv fd 64)
          (unless (null? (Sys poll (list (pair fd (list (lit in)))) 0)) (drain)))))))

; The sender's process: entries a crash left claimed put back, then a look
; at the queue each time a new entry wakes it and every relay-scan seconds,
; to the end of the process.
(def relay-run
  (fn (_ cfg)
    (def root (%opt (lit root) cfg))
    (queue-ready! root)
    (queue-recover! root)
    (def fd (%wake-bind root))
    (let go ()
      (relay-scan! cfg (Sys now))
      (Heap collect)
      (%wait! fd)
      (go))))

(provide mail-server/relay relay-retry relay-give-up relay-scan relay-hosts relay-try relay-notice
         relay-entry relay-name! relay-scan! relay-run)
