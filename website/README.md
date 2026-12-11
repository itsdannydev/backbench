# Backbench website

Plain HTML, CSS and JavaScript: no build step. Open `index.html` in a browser, or serve the folder with any static host.

```
index.html        Home
how-to-play.html  Rules for every game and mode
download.html     Downloads (latest and older versions)
faq.html          Questions and answers
css/style.css     All styles (same colours as the app)
js/releases.js    The list of published versions
js/download.js    Builds the download page
js/site.js        Mobile menu and footer year
img/icon.svg      Logo and favicon
```

## After publishing a release

Add the new version number to the top of `js/releases.js`:

```js
const RELEASES = ["1.2.0", "1.1.0", "1.0.0"];
```

That's all. The download links are built from the version number and point straight at the files on GitHub. File sizes and release dates are read from GitHub's public API (no login) and cached in each visitor's browser. If the API can't be reached, the downloads still work and only the sizes and dates are left out. A release missing from the list still shows up as the latest, as long as the API is reachable.
