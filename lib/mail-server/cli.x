; # x-mail -- a mail client and a mail server on x-lang
;
; ## lib/mail-server/cli.x -- the command line
;
; @author [Jon Ruttan](jonruttan@gmail.com)
; @copyright 2026 Jon Ruttan
; @license MIT No Attribution (MIT-0)
;
;   x -l mail-server -- [OPTIONS] ROOT
;
; ROOT holds a Maildir a user, ROOT/USER, and ROOT/passwd, a USER:HASH line a
; user who may log in.  A protocol listens only when its option names a port:
; there are no default ports, since the ones IANA assigns are below 1024 and
; need root.  The server runs in the foreground until it is stopped.
(module mail-server/cli)

(import x/core/doors int< int=)
(import x/sys/posix)
(import x/sys/file)
(import x/sys/opts)
(import x/sys/socket)
(import x/net/x509)
(import mail/dkim)
(import mail-server/serve server-start)
(import mail-server/relay relay-run)

(def server-version "0.1.0")

; Each protocol's option, and the protocol it listens for.
(def server-protocols
  (list (pair "--smtp" (lit smtp))
        (pair "--submission" (lit submission))
        (pair "--imap" (lit imap))
        (pair "--pop3" (lit pop3))
        (pair "--tls-imap" (lit tls-imap))
        (pair "--tls-pop3" (lit tls-pop3))))

(def server-options
  (Opts declare "x -l mail-server --" "[OPTIONS] ROOT"
    "A mail server over Maildirs: SMTP takes messages for users under ROOT, IMAP and POP3 serve them.\nROOT/USER is USER's Maildir; ROOT/passwd holds USER:HASH, a crypt(3) hash, a user who may log in."
    (list (Opts arg "--smtp" "PORT" "SMTP for mail to users under ROOT")
          (Opts arg "--submission" "PORT" "SMTP submission, after a login")
          (Opts arg "--imap" "PORT" "IMAP")
          (Opts arg "--pop3" "PORT" "POP3")
          (Opts arg "--tls-imap" "PORT" "IMAP under TLS from the start (needs --pem)")
          (Opts arg "--tls-pop3" "PORT" "POP3 under TLS from the start (needs --pem)")
          (Opts arg "--host" "ADDR" "Listen on this IPv4 address only")
          (Opts arg "--pem" "FILE" "A key and its certificates: STARTTLS, STLS and TLS")
          (Opts flag "--auth-in-clear" "Offer logins without TLS")
          (Opts arg "--domain" "NAME" "A mail domain this server is for; may be given again")
          (Opts flag "--relay" "Send users' mail for other domains on (needs --domain)")
          (Opts arg "--dkim-key" "FILE" "Sign relayed mail with this PEM private key, RSA or Ed25519 (needs --relay)")
          (Opts arg "--dkim-selector" "NAME" "The DKIM selector the key is published under")
          (Opts flag "--dkim-record" "Print the DNS TXT record for --dkim-key and exit")
          (Opts flag "-V" "--version" "Print the version and exit")
          (Opts flag "-h" "--help" "Print this help and exit"))
    (pair (lit help) #f)))

(def %say (fn (_ fd text) (Sys fd-write fd text)))

(def %err-text (fn (_ e) (match ((Err err? e) (Err text e)) ((str? e) e) (#t "error"))))

(def %dir? (fn (_ path) (eq? (guard (_ ()) (File type path)) (lit dir))))

; A TCP port from TEXT, 1 to 65535, or nil.
(def server-port
  (fn (_ text)
    (let ((n (guard (_ ()) (%str->number text))))
      (if (if (number? n) (if (int< 0 n) (int< n 65536) #f) #f) n ()))))

; The listeners OPTS ask for, each (PROTOCOL OPTION . PORT), the port nil
; where the option's text is not one.
(def server-wanted
  (fn (_ opts)
    (List map (fn (_ p) (pair (rest p) (pair (first p) (server-port (Opts value opts (first p))))))
      (List filter (fn (_ p) (Opts on? opts (first p))) server-protocols))))

; What is wrong with the command line, or nil: a missing or second ROOT, a
; ROOT that is not a directory, no protocol, a port that is not one, TLS from
; the start with no --pem.
(def server-problem
  (fn (_ opts)
    (def operands (Opts operands opts))
    (def wanted (server-wanted opts))
    (def bad (List filter (fn (_ w) (null? (rest (rest w)))) wanted))
    (def tls? (List any? (fn (_ w) (if (eq? (first w) (lit tls-imap)) #t (eq? (first w) (lit tls-pop3)))) wanted))
    (match
      ((null? operands) "no ROOT given")
      ((not (null? (rest operands))) "one ROOT only")
      ((not (%dir? (first operands))) (Str8 append "not a directory: " (first operands)))
      ((null? wanted) "no protocol given: --smtp, --submission, --imap, --pop3, --tls-imap or --tls-pop3")
      ((not (null? bad)) (Str8 append "not a port: " (Opts value opts (first (rest (first bad))))))
      ((if tls? (not (Opts on? opts "--pem")) #f) "TLS from the start needs --pem")
      ((if (Opts on? opts "--relay") (null? (Opts values opts "--domain")) #f) "--relay needs --domain")
      ((if (Opts on? opts "--dkim-key") (not (Opts on? opts "--dkim-selector")) (Opts on? opts "--dkim-selector"))
        "--dkim-key and --dkim-selector go together")
      ((if (Opts on? opts "--dkim-key") (not (Opts on? opts "--relay")) #f) "--dkim-key needs --relay")
      (#t ()))))

(def %hostname (fn (_) (guard (_ "localhost") (Sys gethostname))))

; The private key in the PEM file PATH, as X509 private-key reads it; a file
; with none raises a label 'value Err that names the file.
(def %dkim-key
  (fn (_ path)
    (guard (e (if (if (Err err? e) (eq? (Err label e) (lit value)) #f)
                (Err raise (lit value) (Str8 append "no private key in " path ": " (Err text e)) path)
                (error e)))
      (X509 private-key (File read-all path)))))

; --dkim-record: the key's TXT record on stdout, and the exit status.
(def %dkim-record
  (fn (_ opts)
    (if (not (Opts on? opts "--dkim-key"))
      (do (%say 2 "mail-server: --dkim-record needs --dkim-key\n") 2)
      (let ((failed (guard (e e) (do (%say 1 (Str8 append (Dkim record (%dkim-key (Opts value opts "--dkim-key"))) "\n")) ()))))
        (if (null? failed) 0
          (do (%say 2 (Str8 append "mail-server: " (%err-text failed) "\n")) 1))))))

; The configuration serve takes, from OPTS: the root, the name, the PEM text,
; logins in the clear, the domains, the relay, and the DKIM selector and key.
(def server-config
  (fn (_ opts)
    (List append
      (list (pair (lit root) (first (Opts operands opts)))
            (pair (lit name) (%hostname)))
      (if (Opts on? opts "--pem") (list (pair (lit pem) (File read-all (Opts value opts "--pem")))) ())
      (if (Opts on? opts "--auth-in-clear") (list (list (lit auth-in-clear))) ())
      (if (null? (Opts values opts "--domain")) () (list (pair (lit domains) (Opts values opts "--domain"))))
      (if (Opts on? opts "--relay") (list (list (lit relay))) ())
      (if (Opts on? opts "--dkim-key")
        (list (pair (lit dkim) (pair (Opts value opts "--dkim-selector") (%dkim-key (Opts value opts "--dkim-key")))))
        ()))))

; With ('relay), the sender's process (mail-server/relay), not waited for.
(def %relay!
  (fn (_ cfg)
    (when (List any? (fn (_ o) (if (pair? o) (eq? (first o) (lit relay)) #f)) cfg)
      (when (int= (Sys fork) 0) (do (relay-run cfg) (Sys exit 0))))))

; Open a listener (PROTOCOL . FD) for each wanted one.
(def %listen
  (fn (_ opts)
    (def host (Opts value opts "--host"))
    (List map
      (fn (_ w)
        (def fd (Socket tcp-listen-on host (rest (rest w))))
        (%say 2 (Str8 str "mail-server: " (first w) " on " (if (null? host) "*" host) ":" (rest (rest w)) "\n"))
        (pair (first w) fd))
      (server-wanted opts))))

; ARGS, the command line after the launcher's options: the exit status.
(def server-main
  (fn (_ args)
    (def opts (Opts parse server-options args))
    (match
      ((not (null? (Opts unknown opts)))
        (do (%say 2 (Str8 append "mail-server: no such option: " (Opts unknown opts) "\n" (Opts usage server-options))) 2))
      ((Opts on? opts "-h") (do (%say 1 (Opts usage server-options)) 0))
      ((Opts on? opts "-V") (do (%say 1 (Str8 append "mail-server " server-version "\n")) 0))
      ((Opts on? opts "--dkim-record") (%dkim-record opts))
      ((not (null? (server-problem opts)))
        (do (%say 2 (Str8 append "mail-server: " (server-problem opts) "\n")) 2))
      (#t
        (let ((failed (guard (e e) (do (def cfg (server-config opts)) (def ls (%listen opts)) (%relay! cfg) (server-start cfg ls) ()))))
          (if (null? failed) 0
            (do (%say 2 (Str8 append "mail-server: " (%err-text failed) "\n")) 1)))))))

(provide mail-server/cli server-main server-options server-version server-protocols server-port server-wanted server-problem server-config)
