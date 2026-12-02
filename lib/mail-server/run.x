; # x-mail -- a mail client and a mail server on x-lang
;
; ## lib/mail-server/run.x -- the entry, the module mail-server/run
;
; @description `x -l mail-server -- [OPTIONS] ROOT`.
; @author [Jon Ruttan](jonruttan@gmail.com)
; @copyright 2026 Jon Ruttan
; @license MIT No Attribution (MIT-0)
;
; Importing it sets the session up and starts nothing; main starts the
; listeners.
(module mail-server/run)
(import mail-server/cli server-main)

(set! %lang-name "mail-server")
(set! %repl-prompt "mail-server> ")

; The operands: what follows the "--" after the launcher's own options.
; x-os's launcher passes the engine's own flags ahead of them, with no "--"
; between; they are left out.
(def %engine-flag?
  (fn (_ a) (List any? (fn (_ f) (str=? a f)) (list "--batch" "--quiet" "--no-color"))))
(def %operands
  (fn (self l) (if (if (null? l) #f (%engine-flag? (first l))) (self (rest l)) l)))

(def main
  (fn (_) (Sys exit (server-main (%operands (rest (Sys args (lit program))))))))

(provide mail-server/run main)
