# Using Home Assistant in the RV

> **Level:** Overview

For the household and guests. You do not need a terminal for any of this.

Home Assistant runs on the little computer in the RV. It only works while you are on the RV's
Wi-Fi. Nothing here is reachable from the internet.

> Setup note: Home Assistant has not been set up yet (the first-run "Welcome" screen is what you
> will see). That is expected: whoever looks after the system finishes it now that the CAN
> adapter has arrived. Until then there is nothing to log in to.

## On a phone, tablet or computer (browser)

1. Join the RV Wi-Fi.
2. Open your browser and go to **https://ha.rv.buzzuti.com**.
3. You should see the Home Assistant login page, with a padlock in the address bar. Sign in.

All the RV's addresses are listed on the start page, **https://rv.buzzuti.com**.

## The Home Assistant app on your phone

1. Install "Home Assistant" from the App Store or Google Play.
2. Open it. When it asks for the server address, type **https://ha.rv.buzzuti.com** (if the app
   finds the server by itself, pick it, or choose the manual option and type that address).
3. Sign in with your Home Assistant name and password.

If the app asks for a different address and the one above does not work, use
**http://notlost.lan:8123** instead. Already set up and it stopped connecting? See
[If the app stops connecting](#if-the-app-stops-connecting).

## If it says "can't connect" or the page does not load

Try these in order, and stop when one works.

1. Check you are on the RV Wi-Fi, not mobile data.
2. Try **http://notlost.lan:8123** instead. It is the same Home Assistant (no padlock, and that
   is fine on the RV Wi-Fi). If that does not load either, try **http://192.168.50.87:8123**,
   the RV computer's own number. For the app, see
   [If the app stops connecting](#if-the-app-stops-connecting).
3. If the name `ha.rv.buzzuti.com` does not load but the fallback does, your phone may be hiding
   it from the RV's network:
   - iPhone or iPad: Settings, your name, iCloud, Private Relay, turn it off (or, for this Wi-Fi
     only: Settings, Wi-Fi, the (i) next to the RV network, turn off "Limit IP Address Tracking").
   - Android: Settings, search for "Private DNS", set it to Off or Automatic.
   Then try **https://ha.rv.buzzuti.com** again. Or just keep using the fallback address.
4. Still nothing: tell whoever looks after the system what you typed and what you saw on the screen.

## If the app stops connecting

If the app says it can't connect, but **http://notlost.lan:8123** opens Home Assistant in your
browser (for example, you have been told the certificate ran out), point the app at that address
until you are told it is fixed. The menu names below differ a little between iPhone and Android and
between app versions; look for the closest match.

1. In the app, open **Settings** (in the menu at the side; if the app only shows an error
   screen, it usually has a Settings button there).
2. Tap **Companion app**, then the RV's server in the list (it may be called "Home").
3. Find the server's address. On Android it is usually called **Home Assistant URL**; on an
   iPhone, look under **Connection** for **Internal URL** and **External URL** (if both are
   there, change both).
4. Change it to **http://notlost.lan:8123** and go back. The app reconnects within a few seconds.
   If it still can't connect, use **http://192.168.50.87:8123** instead.

Can't find that setting? Don't remove the server from the app to add it again: Home Assistant
would treat the phone as a new device, and any automation that sends notifications to this phone
can quietly stop working. Use Home Assistant in the phone's browser at the address from step 4
for now, and tell whoever looks after the system: they can change the app's address with you, or re-add it and fix those
automations.

**Changing it back:** when you are told it is fixed, do the same steps and set the address
back to **https://ha.rv.buzzuti.com**.

## Good to know

- A warning about the connection not being private on **https://ha.rv.buzzuti.com** is not
  normal. Do not click past it; tell whoever looks after the system.
- The fallback address **http://notlost.lan:8123** keeps working when the nicer name does not,
  as long as you are on the RV Wi-Fi. If a phone has Private DNS or Private Relay turned on (see
  step 3 above), it may not find `notlost.lan` either: then use **http://192.168.50.87:8123**,
  the last resort, which works on the RV Wi-Fi whatever the phone's settings.
