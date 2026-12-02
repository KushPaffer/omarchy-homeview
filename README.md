# HomeView for the Omarchy bar

A house icon in the Omarchy bar for your Home Assistant. It fills with the
theme's accent color while something on its tiles is on, and turns the
urgent color when Home Assistant can't be reached. Click it for a small
view like Omarchy's own popups: the tiles you picked for the bar, sorted by
room, to switch lights, dim them, set thermostats, run scenes, and more.
Right-click a room's lights there for each single light. Right-click the
icon to open [HomeView](https://github.com/KushPaffer/homeview), the full
window.

![HomeView, which the icon opens](preview.png)

## Install

The icon reads Home Assistant through the HomeView app, so install that
first and connect Home Assistant in its window. This builds release
[v0.3.0](https://github.com/KushPaffer/homeview/releases/tag/v0.3.0) at its
exact commit, and stops before building if that checkout fails, so what you
build is what was reviewed:

```sh
git clone https://github.com/KushPaffer/homeview &&
  git -C homeview checkout --detach de6d4961d1f326b45a6ed69d6aa1778d46d562c4 &&
  homeview/bin/install
```

Then add the icon:

```sh
omarchy plugin add https://github.com/KushPaffer/omarchy-homeview --enable
```

HomeView signs in with a Home Assistant long-lived access token, stored
readable only by you, and only sends it to the address you entered.
Details are in the
[HomeView README](https://github.com/KushPaffer/homeview#how-it-talks-to-home-assistant).

## Small view

- Tiles are grouped under their rooms, in Home Assistant's floor order.
- Click a tile to switch it; lights get a brightness slider, thermostats
  − and +.
- Right-click a room's lights (a Hue room or light group) for its single
  lights.
- The pencil edits the bar's tiles: add, remove, and reorder them.
- With several Home Assistants (home, office), click the title for the
  list of homes and switch; HomeView's window follows. *Add home* opens
  HomeView to enter the new one's address and token.

The icon asks `homeview status --json --view popup` every 20 seconds, and
every 3 seconds while its view is open. Its input is capped at 4 MiB.

## Remove

```sh
omarchy plugin remove kushpaffer.homeview
```
