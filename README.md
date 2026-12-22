# OpenCode Pi

An iPhone and iPad app for your own OpenCode server. It shows the page your server
serves, so every model, menu and plugin you have there is in the app too, and new ones
appear without an app update.

- Type the server's address once; the login is kept in the iPhone's Keychain.
- Works away from home through your own server, encrypted. No extra app or account.
- Copy, paste, downloads, photos and links work like in any other app.
- iOS 17 or newer, including iOS 27 on the iPhone 11.

Not made by or connected to the OpenCode team.

## Install

Every push builds `OpenCodePi.ipa` (Actions → Build → Artifacts). It is not signed;
install it with a tool that signs it with your own Apple ID, such as Sideloadly.
A free Apple ID needs the app renewed every 7 days.

## Encrypted, at home too

The app uses your https address wherever you are. iOS lets a page draw with the graphics chip
only over https, and without it long chats stutter. If the internet is down, the app uses the
plain home address. The menu shows "Fast drawing: on" when the graphics chip is in use.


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

## Build it yourself

`brew install xcodegen && xcodegen && open OpenCodePi.xcodeproj`
