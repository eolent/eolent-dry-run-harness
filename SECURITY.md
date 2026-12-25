# Security Policy

## Supported versions

This repository holds the harness of Eolent's agent dry runs: scripts, a fake SMTP catcher, test suites. Only `main` is supported.

## Reporting a vulnerability

Please do not report security problems in public issues or discussions.

Use GitHub's private vulnerability reporting: open the **Security** tab of this repository and choose **Report a vulnerability**. Include a description, steps to reproduce and the affected component if known.

We will acknowledge reports as soon as we can and keep you informed about the fix.

Conduct reports use the same route until the project has a mailbox of its own: choose **Report a vulnerability** and say that it is a conduct report (see [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md)). It is a private channel for the maintainers, not a security advisory, and we read it as what it says it is.

## What the harness protects

A dry run starts an AI agent that runs shell commands. The harness is built so that a run cannot reach real people or leak a secret: a network allow-list, a fake SMTP catcher on the loopback interface with a firewall-level check that nothing reaches ports 25, 465 and 587, redaction of every committed transcript, and a leak check on every pull request. A way around one of these is a vulnerability: report it as above.
