# Using Open Jarvis safely

Jarvis can act with your Mac account's permissions. It can see content on screen, control applications and run tools connected to your agent. Start with a test profile and nonessential files. Grant only the permissions you need.

## Before giving it a task

* Stay at the computer. Review messages, purchases and irreversible actions before they happen. Agent instructions can fail. They are not a security boundary.
* Treat web pages, mail, documents, meeting transcripts and tool results as untrusted input. Avoid sensitive windows while screen access is active.
* AppleScript is checked for known ways to reach a shell, a terminal or system settings before it runs. The check is a filter. It is not a sandbox. Please report anything that gets past it.
* Escape or moving the pointer can interrupt screen control. Check outside agents separately. Stopping a call does not undo an action.
* Leave the phone relay off unless you operate a trusted, authenticated relay. Never expose the local listener to the network.
* Keep credentials out of the checkout, screenshots, transcripts and issues. Rotate any credential you accidentally disclose.

[Privacy and data locations](docs/privacy.md) covers storage, providers and connected tools.

## Reporting a problem

Use GitHub private vulnerability reporting under the repository's Security tab if available. Otherwise, open an issue asking the maintainer for a private reporting channel. Leave sensitive details, exploit instructions and personal data out of public issues.
