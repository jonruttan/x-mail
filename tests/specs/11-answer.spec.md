# Answering a message
# @weight 1

mail-client/answer, the message a reply or a forward starts as; then the keys
in the client, on a fresh Maildir to a case.

## a reply

### goes to the sender, in the thread, the text quoted

```x
(import mail-client/answer answer-reply)
(def r (answer-reply (spec-message (list (pair "From" "Ann Lee <ann@a.org>") (pair "To" "me@x.org, bo@b.org") (pair "Date" "Tue, 25 Nov 2026 14:05:00 -0500")
                                         (pair "Subject" "Lunch") (pair "Message-ID" "<2@a>") (pair "References" "<1@a>"))
                                   "Noon?\r\n\r\n> Or one.\r\n\r\n")
                     (list "me@x.org") #f))
(Str8 split "\r\n" (Str8 replace "\r\n\r\n" "\r\n|\r\n" r))
```
---
    ("To: Ann Lee <ann@a.org>" "Subject: Re: Lunch" "In-Reply-To: <2@a>" "References: <1@a> <2@a>" "MIME-Version: 1.0" "Content-Type: text/plain; charset=utf-8" "Content-Transfer-Encoding: 7bit" "|" "On Tue, 25 Nov 2026 14:05:00 -0500, Ann Lee wrote:\n> Noon?\n>\n> > Or one.\n\n")

### whom it goes to: Reply-To before From; to all, the others in Cc, each once, the reader left out

```x
(import mail-client/answer answer-reply)
(import mail/message)
(def who
  (fn (_ fields all?)
    (def m (Message parse (answer-reply (spec-message fields "hi\r\n") (list "me@x.org") all?)))
    (list (Message field m "To") (Message field m "Cc"))))
(def sent (list (pair "From" "ann@a.org") (pair "To" "Me <ME@x.org>, bo@b.org") (pair "Cc" "\"Yu, Cy\" <cy@c.org>, BO@b.org, ann@a.org")))
(list (who sent #f) (who sent #t) (who (pair (pair "Reply-To" "list@l.org") sent) #t))
```
---
    (("ann@a.org" ()) ("ann@a.org" "bo@b.org, \"Yu, Cy\" <cy@c.org>") ("list@l.org" "bo@b.org, \"Yu, Cy\" <cy@c.org>, ann@a.org"))

### to the reader's own message goes where that one went

```x
(import mail-client/answer answer-reply)
(import mail/message)
(def text (spec-message (list (pair "From" "Me <me@x.org>") (pair "To" "bo@b.org") (pair "Cc" "cy@c.org, me@x.org")) "hi\r\n"))
(List map
  (fn (_ all?) (let ((m (Message parse (answer-reply text (list "me@x.org") all?)))) (list (Message field m "To") (Message field m "Cc"))))
  (list #f #t))
```
---
    (("bo@b.org" ()) ("bo@b.org" "cy@c.org"))

### Re: is not put twice; with no Message-ID there is no thread, with no References the one before it is In-Reply-To's

```x
(import mail-client/answer answer-reply)
(import mail/message)
(def m1 (Message parse (answer-reply "From: a@b\nSubject: RE: x\n\nhi\n" () #f)))
(def m2 (Message parse (answer-reply "From: a@b\nIn-Reply-To: <1@b>\nMessage-ID: <2@b>\n\nhi\n" () #f)))
(list (Message field m1 "Subject") (Message field m1 "In-Reply-To") (Message field m1 "References")
      (Message field m2 "Subject") (Message field m2 "References"))
```
---
    ("RE: x" () () "Re:" "<1@b> <2@b>")

### HTML is quoted as it is shown, and an empty text quotes nothing

```x
(import mail-client/compose Compose)
(import mail-client/answer answer-reply)
(def body (fn (_ text) ((Compose make (answer-reply text () #f) 40) body)))
(list (body "From: a@b\nContent-Type: text/html\n\n<p>One <b>two</b></p><p>three</p>\n") (body "From: a@b\n\n"))
```
---
    ("a@b wrote:\n> One two\n>\n> three\n\n" "a@b wrote:\n\n")

### text in Windows-1252 is quoted in UTF-8, names and subjects too; UTF-8 stays as it is

```x
(import mail-client/compose Compose)
(import mail-client/answer answer-reply)
(def f (Compose make (answer-reply "From: =?iso-8859-1?Q?Zo=EB?= <z@z>\nSubject: =?iso-8859-1?Q?Caf=E9?=\nContent-Type: text/plain; charset=windows-1252\nContent-Transfer-Encoding: quoted-printable\n\n=93Ol=E9=94\n" () #f) 40))
(def g (Compose make (answer-reply "From: z@z\nContent-Transfer-Encoding: 8bit\n\nOlé\n" () #f) 40))
(list (f subject) (f body) (g body))
```
---
    ("Re: Café" "Zoë wrote:\n> “Olé”\n\n" "z@z wrote:\n> Olé\n\n")

## a forward

### has the text under the message's fields, its files named and not carried, and no thread

```x
(import mail-client/compose Compose)
(import mail-client/answer answer-forward)
(import mail/message)
(def text
  (answer-forward
    (spec-message (list (pair "From" "ann@a.org") (pair "To" "me@x.org") (pair "Subject" "Plan") (pair "Message-ID" "<1@a>")
                        (pair "Content-Type" "multipart/mixed; boundary=b"))
      "--b\r\n\r\nSee it.\r\n--b\r\nContent-Type: application/pdf\r\nContent-Disposition: attachment; filename=\"plan.pdf\"\r\n\r\nx\r\n--b--\r\n")))
(def m (Message parse text))
(list (List map first (Message fields m)) (Message field m "Subject") (Str8 split "\n" ((Compose make text 40) body)))
```
---
    (("Subject" "MIME-Version" "Content-Type" "Content-Transfer-Encoding") "Fwd: Plan" ("" "---------- Forwarded message ----------" "From: ann@a.org" "Subject: Plan" "To: me@x.org" "Not attached: plan.pdf" "" "See it." ""))

## in the client

### r opens a form on the text, filled in, not changed yet, and marks the message seen

```x
(import mail/maildir)
(def root (spec-maildir))
(spec-put root (list "INBOX") "1795500000.1.h" () "From: ann@a.org\r\nSubject: Lunch\r\n\r\nNoon?\r\n")
(def c (spec-client 12 50 root 1795633500 (list "r")))
(def screen (spec-screen c 12 50))
(client-key! c "x")
(def r (list screen (first (spec-screen c 12 50)) (Maildir flags (first (Maildir messages root (list "INBOX"))))))
(spec-rm root)
r
```
---
    ((" 1 INBOX                  2 Re: Lunch" "To:      ann@a.org" "Cc:" "Bcc:" "Subject: Re: Lunch" "──────────────────────────────────────────────────" "ann@a.org wrote:" "> Noon?" "" "" "" "Enter: write   s: send   d: keep a draft   x: clo") " 1 INBOX" ('seen))

### R leaves the reader's own addresses out; f waits on the To line

```x
(def root (spec-maildir))
(spec-put root (list "INBOX") "1795500000.1.h" () "From: ann@a.org\r\nTo: me@x.org, bo@b.org\r\nSubject: Lunch\r\n\r\nNoon?\r\n")
(def c (spec-client 12 50 root 1795633500 ()))
(client-mine! c "Me <me@x.org>")
(client-key! c "R")
(def all (List take 2 (rest (spec-screen c 12 50))))
(List for-each (fn (_ k) (client-key! c k)) (list "1" "f" "c" "y"))
(def forward (List take 4 (rest (spec-screen c 12 50))))
(spec-rm root)
(list all forward)
```
---
    (("To:      ann@a.org" "Cc:      bo@b.org") ("To:      cy" "Cc:" "Bcc:" "Subject: Fwd: Lunch"))

### the message is marked replied when the reply has gone, in a tab and another folder too; a forward marks nothing

```x
(import mail/maildir)
(def root (spec-maildir))
(spec-put root (list "INBOX") "1795500000.1.h" () "From: ann@a.org\r\nSubject: Lunch\r\n\r\nNoon?\r\n")
(spec-put root (list "Work") "1795500001.1.h" () "From: bo@b.org\r\nSubject: Plan\r\n\r\nWhen?\r\n")
(def flags (fn (_ folder) (Maildir flags (first (Maildir messages root (list folder))))))
(def c (spec-client 12 60 root 1795633500 (list 'enter "1" 'complete 'complete "j" 'enter "2" "r")))
(def before (flags "INBOX"))
(client-sent! c () (client-text c))
(def after (list (flags "INBOX") (client-message c)))
(List for-each (fn (_ k) (client-key! c k)) (list "1" "f" "x@y.org"))
(client-sent! c () (client-text c))
(def r (list before after (flags "Work")))
(spec-rm root)
r
```
---
    (('seen) (('replied 'seen) "sent") ('seen))

### a message deleted since is no failure, and there has to be a message

```x
(import mail/maildir)
(def root (spec-maildir))
(def c (spec-client 12 60 root 1795633500 (list "r")))
(def none (client-message c))
(List for-each (fn (_ k) (client-key! c k)) (list "?" "f"))
(def help (client-message c))
(spec-put root (list "INBOX") "1795500000.1.h" () "From: ann@a.org\r\n\r\nNoon?\r\n")
(def d (spec-client 12 60 root 1795633500 (list "r")))
(Maildir delete! root (list "INBOX") (first (Maildir messages root (list "INBOX"))))
(client-sent! d () (client-text d))
(def r (list none help (client-message d)))
(spec-rm root)
r
```
---
    ("no message here to answer" "no message here to answer" "sent")
