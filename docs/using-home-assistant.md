# Using Home Assistant in the RV

For Jenn and guests. You do not need a terminal for any of this.

Home Assistant runs on the little computer in the RV. It only works while you are on the RV's
Wi-Fi. Nothing here is reachable from the internet.

> Setup note: Home Assistant has not been set up yet (the first-run "Welcome" screen is what you
> will see). That is expected: Ryan finishes it now that the CAN adapter has arrived. Until then
> there is nothing to log in to.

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
**http://notlost.lan:8123** instead.

## If it says "can't connect" or the page does not load

Try these in order, and stop when one works.

1. Check you are on the RV Wi-Fi, not mobile data.
2. Try **http://notlost.lan:8123** instead. It is the same Home Assistant (no padlock, and that
   is fine on the RV Wi-Fi).
3. If the name `ha.rv.buzzuti.com` does not load but the fallback does, your phone may be hiding
   it from the RV's network:
   - iPhone or iPad: Settings, your name, iCloud, Private Relay, turn it off (or, for this Wi-Fi
     only: Settings, Wi-Fi, the (i) next to the RV network, turn off "Limit IP Address Tracking").
   - Android: Settings, search for "Private DNS", set it to Off or Automatic.
   Then try **https://ha.rv.buzzuti.com** again. Or just keep using the fallback address.
4. Still nothing: tell Ryan what you typed and what you saw on the screen.

## Good to know

- A warning about the connection not being private on **https://ha.rv.buzzuti.com** is not
  normal. Do not click past it; tell Ryan.
- The fallback address `http://notlost.lan:8123` always works on the RV Wi-Fi, even if the
  nicer name does not.
