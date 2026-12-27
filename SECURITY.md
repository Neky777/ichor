# Reporting a security issue in ICHOR

Please keep sensitive details out of public issues, pull requests and
discussions. Select **Security → Report a vulnerability** on the
[GitHub repository](https://github.com/Neky777/ichor/security)
when the button is available. If it is missing, open an issue asking
@Neky777 to enable private reporting. Leave all technical details out
of that request.

In the private report, include the commit, platform, affected component,
observed impact and the smallest synthetic example that reproduces it.
Replace terminal recordings with a short byte stream. Remove command
history, environment values, session identifiers, credentials and
customer data. Note whether the issue affects the headless core, C API,
renderer or standalone app.

## Trust boundaries

The core consumes terminal output. The host controls process creation,
PTYs and access to local resources. The standalone app runs a real shell.
Use disposable sessions for tests and inspect text before pasting it
into a shell.
