# The server's command line
# @weight 1

mail-server/cli: ports, the listeners asked for, what is refused, and the
configuration the listeners take.

## ports

### 1 to 65535; anything else is not a port

```x
(import mail-server/cli server-main server-options server-port server-wanted server-problem server-config)
(List map server-port (list "25" "65535" "0" "65536" "-1" "x" ""))
```
---
    (25 65535 () () () () ())

## the command line

### the listeners asked for, in the order the options are listed, each its option and port

```x
(import x/sys/opts)
(import mail-server/cli server-main server-options server-port server-wanted server-problem server-config)
(List map rest (server-wanted (Opts parse server-options (list "--imap" "1143" "--smtp" "2525" "/r"))))
```
---
    (("--smtp" . 2525) ("--imap" . 1143))

### what is refused, in the order it is looked for; a good line is nil

```x
(import x/sys/opts)
(import mail-server/cli server-main server-options server-port server-wanted server-problem server-config)
(def root (spec-maildir))
(def problem (fn (_ . args) (server-problem (Opts parse server-options args))))
(def r (list (problem)
             (problem "--imap" "1143" root "x")
             (problem "--imap" "1143" "/no/such/root")
             (problem root)
             (problem "--imap" "x" root)
             (problem "--tls-imap" "993" root)
             (problem "--imap" "1143" "--tls-pop3" "1995" "--pem" "k.pem" root)
             (problem "--smtp" "2525" "--relay" root)
             (problem "--smtp" "2525" "--relay" "--domain" "a.example" root)))
(spec-rm root)
r
```
---
    ("no ROOT given" "one ROOT only" "not a directory: /no/such/root" "no protocol given: --smtp, --submission, --imap, --pop3, --tls-imap or --tls-pop3" "not a port: x" "TLS from the start needs --pem" () "--relay needs --domain" ())

### the configuration: the root, a name, logins in the clear when asked

```x
(import x/sys/opts)
(import x/type/assoc)
(import mail-server/cli server-main server-options server-port server-wanted server-problem server-config)
(def cfg (server-config (Opts parse server-options (list "--imap" "1143" "--auth-in-clear" "/r"))))
(list (rest (Assoc find 'root cfg)) (str? (rest (Assoc find 'name cfg)))
      (List any? (fn (_ o) (if (pair? o) (eq? (first o) 'auth-in-clear) #f)) cfg)
      (Assoc find 'pem cfg))
```
---
    ("/r" #t #t ())

### the configuration: each --domain in order, and the relay when asked

```x
(import x/sys/opts)
(import x/type/assoc)
(import mail-server/cli server-main server-options server-port server-wanted server-problem server-config)
(def relay? (fn (_ cfg) (List any? (fn (_ o) (if (pair? o) (eq? (first o) 'relay) #f)) cfg)))
(def a (server-config (Opts parse server-options (list "--smtp" "2525" "--domain" "a.example" "--domain" "B.example" "--relay" "/r"))))
(def b (server-config (Opts parse server-options (list "--smtp" "2525" "/r"))))
(list (rest (Assoc find 'domains a)) (relay? a) (Assoc find 'domains b) (relay? b))
```
---
    (("a.example" "B.example") #t () #f)

### DKIM: a key and a selector go together, and need the relay

```x
(import x/sys/opts)
(import mail-server/cli server-main server-options server-port server-wanted server-problem server-config)
(def root (spec-maildir))
(def problem (fn (_ . args) (server-problem (Opts parse server-options args))))
(def r (list (problem "--smtp" "2525" "--dkim-key" "k.pem" root)
             (problem "--smtp" "2525" "--dkim-selector" "mail" root)
             (problem "--smtp" "2525" "--dkim-key" "k.pem" "--dkim-selector" "mail" root)
             (problem "--smtp" "2525" "--domain" "a.example" "--relay" "--dkim-key" "k.pem" "--dkim-selector" "mail" root)))
(spec-rm root)
r
```
---
    ("--dkim-key and --dkim-selector go together" "--dkim-key and --dkim-selector go together" "--dkim-key needs --relay" ())

### the configuration: the selector and the key read from the PEM file; a file with no key is refused

```x
(import x/sys/opts)
(import x/sys/proc)
(import x/sys/posix)
(import x/sys/file)
(import x/type/assoc)
(import mail-server/cli server-main server-options server-port server-wanted server-problem server-config)
(def dir (spec-maildir))
(def pem (Str8 append dir "/dkim.pem"))
(Proc run! (list "/bin/sh" "-c" (Str8 append "openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out " pem " 2>/dev/null")))
(File write-all (Str8 append dir "/none.pem") "no key here\n")
(def config (fn (_ file) (server-config (Opts parse server-options
  (list "--smtp" "2525" "--domain" "a.example" "--relay" "--dkim-key" file "--dkim-selector" "mail" dir)))))
(def dkim (rest (Assoc find 'dkim (config pem))))
(def r (list (first dkim) (first (rest dkim))
             (guard (e (list (Err label e) (Str8 starts? (Str8 append "no private key in " dir "/none.pem") (Err text e))))
               (config (Str8 append dir "/none.pem")))))
(spec-rm dir)
r
```
---
    ("mail" 'rsa ('value #t))

### --dkim-record needs --dkim-key, and a key file that is not one is 1

```x
(import x/sys/file)
(import mail-server/cli server-main server-options server-port server-wanted server-problem server-config)
(def dir (spec-maildir))
(File write-all (Str8 append dir "/none.pem") "no key here\n")
(def r (list (server-main (list "--dkim-record")) (server-main (list "--dkim-record" "--dkim-key" (Str8 append dir "/none.pem")))))
(spec-rm dir)
r
```
---
    (2 1)

### -V prints the version, an unknown option and a refused line are 2

```x
(import mail-server/cli server-main server-options server-port server-wanted server-problem server-config)
(list (server-main (list "-V")) (server-main (list "--nope")) (server-main ()))
```
---
    (0 2 2)
