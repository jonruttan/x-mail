# The server's users
# @weight 2

mail-server/users: which names the server takes, the passwd file, the
crypt(3) forms a login is checked against, and where a user's mail is.

## the fixture

### a server root: a Maildir a user, and a passwd file when one is given

```x
(import mail-server/users users-name? users-store users-hash users-crypt-match? users-check users-local)
(import x/sys/file)
(import x/codec/crypt)
(import mail/maildir)
(def %su-root
  (fn (_ passwd users)
    (def root (spec-maildir))
    (List for-each
      (fn (_ u) (do (File mkdir (Str8 append root "/" u) 448) (Maildir create! (Str8 append root "/" u) (list "INBOX"))))
      users)
    (unless (null? passwd) (File write-all (Str8 append root "/passwd") passwd))
    root))
(str? (%su-root () ()))
```
---
    #t

## names

### printable ASCII with no / or :, not led by a dot

```x
(import mail-server/users users-name? users-store users-hash users-crypt-match? users-check users-local)
(List map users-name? (list "ann" "" ".ann" "a/b" "a:b" "a b" "ann.b" "a~b"))
```
---
    (#t #f #f #f #f #f #t #t)

## hashes

### DES, $1$, $5$ and $6$ are checked; another form and a bare password match nothing

```x
(import mail-server/users users-name? users-store users-hash users-crypt-match? users-check users-local)
(def h6 (Crypt sha512 "pw" "rounds=1000$saltsalt"))
(def h5 (Crypt sha256 "pw" "rounds=1000$salt"))
(def h1 (Crypt md5 "pw" "salt"))
(list (users-crypt-match? "pw" "abzlUXK5ed5rs") (users-crypt-match? "px" "abzlUXK5ed5rs")
      (users-crypt-match? "pw" h6) (users-crypt-match? "px" h6)
      (users-crypt-match? "pw" h5) (users-crypt-match? "px" h5)
      (users-crypt-match? "pw" h1) (users-crypt-match? "px" h1)
      (users-crypt-match? "pw" "$2b$10$abcdefghijklmnopqrstuv") (users-crypt-match? "pw" "pw"))
```
---
    (#t #f #t #f #t #f #t #f #f #f)

## the passwd file

### a user's hash: fields after it left, a CR left, the last line with no newline; a prefix of a name is not the name

```x
(import mail-server/users users-name? users-store users-hash users-crypt-match? users-check users-local)
(def root (%su-root "bo:x1:1000\r\nann:x2\ncy:x3" ()))
(def r (List map (fn (_ u) (users-hash root u)) (list "ann" "bo" "cy" "an" "dee")))
(spec-rm root)
r
```
---
    ("x2" "x1" "x3" () ())

### no passwd file: no user

```x
(import mail-server/users users-name? users-store users-hash users-crypt-match? users-check users-local)
(def root (%su-root () (list "ann")))
(def r (null? (users-hash root "ann")))
(spec-rm root)
r
```
---
    #t

## stores and recipients

### a user's Maildir; none for a user with none, nor for a name the server does not take

```x
(import mail-server/users users-name? users-store users-hash users-crypt-match? users-check users-local)
(def root (%su-root () (list "ann")))
(def r (list (Str8 =? (users-store root "ann") (Str8 append root "/ann"))
             (users-store root "bo") (users-store root "../ann") (users-store root ".")))
(spec-rm root)
r
```
---
    (#t () () ())

### an address's user: the local part, before the last @, or all of it; case kept

```x
(import mail-server/users users-name? users-store users-hash users-crypt-match? users-check users-local)
(def root (%su-root () (list "ann")))
(def r (List map (fn (_ a) (users-local root a)) (list "ann@example.org" "ann" "Ann@example.org" "bo@example.org" "x@ann@example.org")))
(spec-rm root)
r
```
---
    ("ann" "ann" () () ())

## logins

### a right password; a wrong one; a user with no Maildir; a user with no passwd line

```x
(import mail-server/users users-name? users-store users-hash users-crypt-match? users-check users-local)
(def h (Crypt sha512 "pw" "rounds=1000$saltsalt"))
(def root (%su-root (Str8 append "ann:" h "\nbo:" h "\n") (list "ann" "cy")))
(def r (list (users-check root "ann" "pw") (users-check root "ann" "px") (users-check root "bo" "pw") (users-check root "cy" "pw")))
(spec-rm root)
r
```
---
    (#t #f #f #f)
