# mail-client card

## Run

```sh
x -l mail-client -- MAILDIR               # the client on that Maildir
x -l mail-client --                       # on $MAILDIR, else ~/Maildir
x -l mail-client -- -V -> mail-client 0.1.0
x -l mail-client -- -h | grep -c '^Usage: x -l mail-client --' -> 1
x -l mail-client -- /no 2>&1 | tail -1 -> mail-client: not a Maildir: /no
x -l mail-client -- /nosuch 2>/dev/null; echo $? -> 1
x -l mail-client -- --nope 2>/dev/null; echo $? -> 2
MAILDIR=/n x -l mail-client -- 2>&1 | tail -1 -> mail-client: not a Maildir: /n
x -l mail-client -- --send FILE           # send FILE, a copy into Sent
x -l mail-client -- --send a b 2>/dev/null; echo $? -> 2
x -l mail-client -- --send --config /no /dev/null; echo $? -> 1
```

| Option                 | Is                                               |
|------------------------|--------------------------------------------------|
| `MAILDIR`              | the Maildir: `cur`, `new` and `tmp` in it        |
| `--send [FILE]`        | send FILE, else standard input; a copy into Sent |
| `--config FILE`        | the settings (`~/.config/mail-client/config.xon`) |
| `-V` `--version`       | print the version and exit                       |
| `-h` `--help`          | print the help and exit                          |

| Status                 | Is                                               |
|------------------------|--------------------------------------------------|
| `0`                    | quit; sent, every recipient taken                |
| `1`                    | not a Maildir or a terminal, an error, a refusal |
| `2`                    | no such option                                   |

| Setting                | Is                                               |
|------------------------|--------------------------------------------------|
| `(from "NAME <ADDR>")` | the From of a message that has none              |
| `(smtp (host "H") ...)` | the submission server                           |
| `(port N)`             | 587, or 465 with `(tls implicit)`                |
| `(tls starttls)`       | the default; `implicit`; `none`, this machine only |
| `(user "U")`           | log in as U                                      |
| `(password-command "C")` | the password: C's output; else asked           |
| `(insecure)`           | skip the certificate check, this machine only    |

## Screen

| Pane                   | Is                                               |
|------------------------|--------------------------------------------------|
| left                   | the folders: Maildir++ dot folders               |
| right, top             | the folder's messages, newest first              |
| right, below           | the selected message                             |
| a tab                  | a message opened, or one being written           |

## Keys

| Key                    | Does                                             |
|------------------------|--------------------------------------------------|
| `j` `Down`, `k` `Up`   | a line down, up, in the focused pane             |
| `Space` `PgDn`         | a page down                                      |
| `b` `PgUp`             | a page up                                        |
| `g` `Home`, `G` `End`  | the top, the bottom                              |
| `Tab`                  | the next of folders, list and preview            |
| `F`                    | hide or show the folders                         |
| `Enter`                | a folder's messages; a message in a tab          |
| `J`, `K`               | the next, the previous message                   |
| `Space` in the list    | the preview a page on, then the next message     |
| `]`, `[`, `1`-`9`      | the next, the previous, that tab                 |
| `x`                    | close the tab; the folder view stays             |
| `c`                    | write a message, in a tab                        |
| `r`, `R`               | reply; reply to everybody it went to             |
| `f`                    | forward the text, not the files                  |
| `?`                    | the keys                                         |
| `Ctrl-L`               | draw the screen again                            |
| `q` `Ctrl-C`           | quit; asks when a message is not kept            |

| Key, writing           | Does                                             |
|------------------------|--------------------------------------------------|
| `Tab` `Enter` `Down`   | the next line, then the text                     |
| `Up`                   | the line before                                  |
| `Esc`                  | from a line to the text                          |
| `Enter` on the text    | edit it with vi; `ZZ` comes back with it         |
| `s` on the text        | send, asked first; a copy into Sent              |
| `d` on the text        | keep it in Drafts; `Enter` there opens it again  |
| `x` on the text        | close; asks when it has changed                  |
| `Tab` on the text      | the To line                                      |

| Message                | Is                                               |
|------------------------|--------------------------------------------------|
| opened, or answered    | marked seen                                      |
| a reply to it sent     | marked replied                                   |
| in the preview         | left as it is                                    |

## Differs

| From a mail client     | The README's                                     |
|------------------------|--------------------------------------------------|
| writing a message      | plain text, with vi; no files                    |
| sending                | to one submission server; no outbox, no retry    |
| fetching               | not yet: a local Maildir only                    |

## More

| Where                  | What                                             |
|------------------------|--------------------------------------------------|
| `README.md`            | install and the keys                             |
| `lib/mail-client/`     | the client, the store, sending, the command line |
| x-lib-mail             | the `mail` library: messages, MIME, Maildir      |
