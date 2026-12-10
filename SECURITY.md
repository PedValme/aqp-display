# Security

aqp-display writes a display override under `/Library/Displays` with administrator rights and sends DDC commands to
monitors. If you find a way to make it run something other than that override write as root, write outside its
paths, or harm a monitor without the user's confirmation, please report it privately.

## Reporting
Use GitHub's private vulnerability reporting: the **Security** tab of this repository, then **Report a
vulnerability**. Please do not open a public issue for it. Include the macOS version, the Mac model, the command you
ran and what happened.

This is a small project maintained in spare time: reports are read and answered as soon as possible, and fixes go to
the latest version on `main` only.
