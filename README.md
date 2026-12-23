# OpenCode Pi

An iPhone and iPad app for your own OpenCode server. The whole app is on the phone: chats,
message box, model picker and lists are drawn by iOS itself. Only text goes back and forth.
The chats live on your server, so the app and the website always show the same history.

- New chats in any folder, with any model and thinking level your server has.
- Answers appear while they are written, with formatted text, code, tables and pictures.
- See every step: commands, file changes and helpers. Answer questions and permissions.
- `/persist` runs with time left, checklist, pause and stop. Watch and stop helpers.
- Build or Plan, all changed files, how full a chat is, and what is left of the Go plan.
- Pin chats, ask again, let answers be read out loud, talk instead of typing.
- Commands such as `/persist`, photos, files, search, rename, archive and delete.
- Type the server's address once; the login is kept in the iPhone's Keychain.
- Works away from home through your own server, encrypted. No extra app or account.
- iOS 18 or newer, including iOS 27 on the iPhone 11.

Not made by or connected to the OpenCode team.

## Install

Every push builds `OpenCodePi.ipa` (Actions → Build → Artifacts). It is not signed;
install it with a tool that signs it with your own Apple ID, such as Sideloadly.
A free Apple ID needs the app renewed every 7 days.

## Encrypted, at home too

The app uses your https address wherever you are, so nothing travels in the open. If the
internet is down, it uses the plain home address.


`ci/proxy.js` sits in front of OpenCode and has two doors:

- **Home** (port 645, home network only): the normal page. The app pairs here once with
  your password and gets its own secret key.
- **Outside** (port 6455 on the server itself, behind your web server's HTTPS): answers
  only paired phones. Everyone else gets "Not Found", without a login page. A paired
  phone still needs the password.

While the https address works, the home door sends paired phones there too, because pages draw
much faster over https. It also writes start and scroll speeds to `~/.opencode/speed.log`
(numbers only, no chat text).

Put your https address in `~/.opencode/outside-url`. List phones with
`node webui-server.js devices`, lock one out with `node webui-server.js devices remove <id>`.
Tests: `node --test ci/door.test.mjs`.

`ci/wire.test.mjs` sends what the app sends to a real OpenCode server with a pretend model
(`ci/fake-model.mjs`) and checks that the website's history has it.

## Build it yourself

`brew install xcodegen && xcodegen && open OpenCodePi.xcodeproj`
