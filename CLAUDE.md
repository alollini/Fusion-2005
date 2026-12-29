# Fusion-2005 - instructions for Claude

A Debian computer whose only desktop is Mac OS X Tiger 10.4.11, run full
screen by Ptolemy-Ports (PP), for Alex (GitHub: alollini). This repository
holds the tool that builds the bootable USB key. Read docs/manual.txt
first: it has the plan, the decisions and why. Update it every round (the
sections touched + one changelog line).

## Rules
- Order: stable, reliable, then fast, then new features.
- Take before writing: PP, ShapeShiftShaver (SSS), classic-mac-tools and
  Debian's own packages first. Smallest code. One piece, one home
  (ORCHESTRE 006): Fusion writes nothing in Tiger nor in the emulator, it
  asks PP by mailbox; all that is installed in Tiger is PP's "10.4.13
  alollini". Here: what runs under Debian (the cloner, the key, the
  session without a desktop, the index for Cmd-F, the snapshots, the
  Wi-Fi menu). A piece written elsewhere is copied as it is, its
  repository and commit noted. Never two versions.
- Nothing that "should work in principle" is called done. A thing is done
  when the action that ends the work (save, print, eject, start again) has
  been seen to work, and docs/manual.txt says where and by whom.
- Never in the repository, in a release or in a log: Apple software, a
  Tiger disk, a ROM, a licence; passwords, keys, keychains, Wi-Fi
  secrets, a Firefox profile; the name, address or layout of Alex's
  computers and server. The tool takes these from the computer it runs
  on, at run time: /etc/cloner.conf, lines key=value, read and never run.
  Alex's own file is given to him in his private thread, with each script
  that needs a new line in it; cloner/cloner.conf.exemple is the neutral
  model.
- The cloner erases disks. Every change to it is tried on simulated disks
  (CLONER_ESSAI) before a push, and nothing is erased before the user has
  typed the word asked for.
- Before touching a window or a key: "doc/UX guidelines.txt" in
  classic-mac-tools (draft 7), the one text for interface rules: refer to
  it, never copy it. The host is never seen.
- Commits: name alollini, 12020669+alollini@users.noreply.github.com.
  Never force-push.

## GitHub
docs/github.txt: traps, builds, issues, the repositories of others. Read it
at the start of each round that touches GitHub.

## Thrift (Alex)
- GitHub: a push builds nothing. One workflow, started by Alex only
  (Actions > "Build and release" > Run workflow). Claude never starts it.
  Releases are signed with the SSH key of the secret SIGNING_KEY, the same
  as in the four other repositories.
- Tokens: read the lines needed, not whole files.

## Versions
f1, f2, f3... The number is the first line of version.txt; notes in
docs/release-notes/fN.md.

## Threads
docs/threads.txt is this project's mailbox, same format as SSS's and
PP's. Each thread writes only in its own repository. Start of a round:
read the others'; end of a round: write here what changes for them.
- Ptolemy-Ports: docs/threads.txt
- ShapeShiftShaver: docs/threads.txt
- classic-mac-tools: FILS.txt, at its root
- espacelollini-gaia-voyage-dev: FILS.txt
Coordination sends "ORCHESTRE" files through Alex.

## Alex
- Answers in French, .txt files rather than .md, reasons and confidence
  levels, full commands with full paths, sudo or not. No new procedure to
  remember: do the work, ask for one thing at a time.
- A round ends with ONE trial at most for Alex, in one line: what, on
  which computer, what he must see. A trial on a disk of work comes only
  after the same trial on a copy or on a disk without value.
