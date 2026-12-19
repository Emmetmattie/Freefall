# Security

## Reporting a problem

Please use GitHub's private "Report a vulnerability" button on the Security tab, not a public issue.

## What protects you

- Below Full Access, files that hold secrets or that run by themselves (SSH keys, browser data, `.env`, LaunchAgents, shell profiles and so on) always ask first. Links are followed and case is ignored.
- Approval boxes show the command or content, and say when some of it is cut off.
- Service sign-ins use OAuth with PKCE, https only, and can't ask for a token meant for another service.
- Connected-service sign-ins and API keys are kept in the Keychain. A token you paste by hand for a service is kept in `mcp.json`, readable only by your account.
- The app uses the hardened runtime, so other programs can't load code into it.
- The voice model must match a pinned checksum.
- Below Full Access, saving or forgetting a memory asks first, so a page can't quietly plant one.
- The voice lock refuses everyone if its voiceprint or model goes missing.

## Known limits

- **Prompt injection.** Text on a page, in an email or in a file can try to steer the AI. It is told to ignore this, but no AI does so reliably. On Full Access nothing but OpenAI's own flags stands in the way.
- **Balanced doesn't ask before clicks.** Asking before sending or buying by clicking depends on the AI following its instructions. Ask Every Time doesn't rely on that.
- **The voice lock isn't a password.** A good recording could fool it.
- **Texting trusts your iMessage account.** Anyone with your unlocked phone can use it and answer approvals.
- **Programs already running as you** can change Freefall's settings or use its Fusion folder. It can't defend against those.
- **Connected services** you add as a command are programs running on your Mac with your access.
- **Shared builds aren't notarized** by Apple.
