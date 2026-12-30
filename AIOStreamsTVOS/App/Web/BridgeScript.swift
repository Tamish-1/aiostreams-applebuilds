import Foundation
import UIKit

/**
 * The script WebKit runs at document start, in the main frame, before the
 * page's own (AIOWebView, the `aiostv` scheme). It gives the page
 * `window.aiostreamsApp`, the bridge AIOStreams' Android app gives it
 * (protocol 2), so the web app lays itself out for a TV and plays through
 * this app's player.
 *
 * Page to app: `webkit.messageHandlers.aiostreamsNative.postMessage(json)`. App to page:
 * `window.__aioReceive(message)`, which the app runs by evaluating it in the page.
 *
 * Beside the facts it puts the app's copy of the page's storage back (WebStorage),
 * keeps the update notice setting, the player's picture-in-picture button, `hello`
 * and `__aioTV`, the remote's extras, as the WebKit builds' bridge had it.
 */
enum BridgeScript {
    /// The page's origin, under which the app keeps its copy of the page's storage.
    static let origin = "aiostv://localhost"

    /// `subtitleFont` is whether the app still has the font it was given, which tvOS may have cleared (patches/web/0178).
    /// `storage` is the app's copy of localStorage by origin, as JSON; `load` the page load whose writes it takes (WebStorage's `begin`), sent with each.
    static func make(version: String, device: String, deviceId: String, hours24: Bool,
                     subtitleFont: Bool, storage: String, load: String) -> String {
        template
            .replacingOccurrences(of: "__VERSION__", with: literal(version))
            .replacingOccurrences(of: "__DEVICE__", with: literal(device))
            .replacingOccurrences(of: "__DEVICE_ID__", with: literal(deviceId))
            .replacingOccurrences(of: "__SYSTEM_VERSION__", with: literal(UIDevice.current.systemVersion))
            .replacingOccurrences(of: "__HOURS24__", with: hours24 ? "true" : "false")
            .replacingOccurrences(of: "__SUBTITLE_FONT__", with: subtitleFont ? "true" : "false")
            .replacingOccurrences(of: "__STORAGE_LOAD__", with: literal(load))
            // Last, as the copy can hold any of the names above.
            .replacingOccurrences(of: "__STORAGE__", with: storage)
    }

    private static func literal(_ text: String) -> String {
        JSON.string([text]).map { String($0.dropFirst().dropLast()) } ?? "\"\""
    }

    private static let template = #"""
(function () {
  if (window.top !== window || window.aiostreamsApp) return;
  var handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.aiostreamsNative;
  if (!handler) return;
  var listeners = new Set();
  function post(message) {
    try {
      handler.postMessage(JSON.stringify(message));
    } catch (error) {
      console.error(error);
    }
  }

  /*
   * Artwork otherwise goes through workers that shrink it on OffscreenCanvas
   * and hand back blob URLs, which tvOS's WebKit shows as broken images.
   * Without OffscreenCanvas the page loads each picture as a plain <img>.
   */
  try {
    delete window.OffscreenCanvas;
  } catch (error) {}
  /*
   * The page asks for artwork at devicePixelRatio times its size, and tvOS
   * reports 2 on a 4K TV, so each backdrop comes as a 3840-wide picture,
   * 33 MB once decoded. A page of rows and backdrops then runs WebKit's
   * process out of memory while browsing. At 1 it takes the 1080p sizes, a
   * quarter of the memory; tvOS's own apps draw artwork at that size too.
   */
  try {
    Object.defineProperty(window, 'devicePixelRatio', { get: function () { return 1; }, configurable: true });
  } catch (error) {}

  /*
   * A `player-frame` is in the page's pixels: the page's width in the same measure goes with it, and the
   * app maps the frame by its page view's width over this (VideoStage). A load is held to the end of its
   * turn, with whatever follows it in that turn, in order, and goes out marked `framed` when the page has
   * a frame set by then: the app keeps the TV's mode for it rather than blanking to match a muted preview.
   */
  var framed = false;
  var heldMessages = null;
  /** When Back last came: over the Search page's keys, it's what takes focus to the page's navigation. */
  var backAt = -1000;
  function flush() {
    var messages = heldMessages;
    heldMessages = null;
    if (framed) messages[0] = Object.assign({}, messages[0], { framed: true });
    messages.forEach(post);
  }
  function send(message) {
    if (message && message.type === 'player-frame') {
      framed = !!message.frame;
      if (message.frame) message = Object.assign({}, message, { pageWidth: window.innerWidth });
    }
    if (heldMessages) return void heldMessages.push(message);
    if (message && message.type === 'player-load') {
      heldMessages = [message];
      Promise.resolve().then(flush);
      return;
    }
    post(message);
  }

  /*
   * The app's messages for the page, run by the app as
   * `window.__aioReceive(message)` (AIOWebView's evaluate JavaScript).
   */
  Object.defineProperty(window, '__aioReceive', {
    value: function (message) {
      if (message && message.type === 'back') backAt = performance.now();
      listeners.forEach(function (listener) {
        try {
          listener(message);
        } catch (error) {
          console.error(error);
        }
      });
    },
  });

  /*
   * tvOS can drop a web view's stored data between launches, and with it the
   * page's sign-in. The app keeps a copy of localStorage (by origin, WebStorage), puts
   * back what is missing as the page starts, and hears of every change.
   */
  try {
    var saved = __STORAGE__ && __STORAGE__[location.origin];
    if (saved && typeof saved === 'object') {
      Object.keys(saved).forEach(function (key) {
        if (typeof saved[key] === 'string' && localStorage.getItem(key) === null) localStorage.setItem(key, saved[key]);
      });
    }
  } catch (error) {}
  try {
    var storeProto = Storage.prototype;
    var setItem = storeProto.setItem, removeItem = storeProto.removeItem, clear = storeProto.clear;
    var local = function (store) {
      try {
        return store === window.localStorage;
      } catch (error) {
        return false;
      }
    };
    var origin = location.origin;
    // This load's id, without which the app takes none of these: through a reset of the app's data, the
    // page it replaces still writes until the new one loads.
    var storageLoad = __STORAGE_LOAD__;
    storeProto.setItem = function (key, value) {
      setItem.call(this, key, value);
      if (local(this)) send({ type: 'tvos-storage', origin: origin, load: storageLoad, key: String(key), value: String(value) });
    };
    storeProto.removeItem = function (key) {
      removeItem.call(this, key);
      if (local(this)) send({ type: 'tvos-storage', origin: origin, load: storageLoad, key: String(key), value: null });
    };
    storeProto.clear = function () {
      clear.call(this);
      if (local(this)) send({ type: 'tvos-storage', origin: origin, load: storageLoad, clear: true });
    };
    // Once the page has started, all it holds, which brings the app's copy up to it (WebStorage's
    // `snapshot`): a value the copy had no room for as it was written, or pushed out for another, gets
    // its chance again, rather than waiting for the page to write that key again.
    var snapshot = function () {
      try {
        var all = {};
        for (var i = 0; i < localStorage.length; i++) {
          var key = localStorage.key(i);
          if (key === null) continue;
          var value = localStorage.getItem(key);
          if (value !== null) all[key] = value;
        }
        send({ type: 'tvos-storage', origin: origin, load: storageLoad, snapshot: all });
      } catch (error) {}
    };
    addEventListener('load', function () { setTimeout(snapshot, 5000); }, { once: true });
  } catch (error) {}

  var UPDATE_NOTICE = 'aiostreams-web-app-update-notice';
  var toldNotice = null;
  // Settings > About > Update notices, which the app's notice of a newer release follows. The page keeps
  // it as JSON, absent while on.
  function tellNotice() {
    var on = true;
    try {
      on = JSON.parse(localStorage.getItem(UPDATE_NOTICE) || 'true') !== false;
    } catch (error) {}
    if (on === toldNotice) return;
    toldNotice = on;
    post({ type: 'tvos-update-notice', on: on });
  }

  try {
    var proto = Storage.prototype;
    ['setItem', 'removeItem', 'clear'].forEach(function (name) {
      var method = proto[name];
      proto[name] = function (key) {
        method.apply(this, arguments);
        if (name === 'clear' || String(key) === UPDATE_NOTICE) tellNotice();
      };
    });
  } catch (error) {}
  try {
    tellNotice();
  } catch (error) {}

  window.aiostreamsApp = Object.freeze({
    protocol: 2,
    version: __VERSION__,
    // The page's own Apple TV host (tvos.ts), as upstream's Apple TV app is, with this app's parts in
    // patches/web/0200. `appleTv` below tells this app from upstream's.
    platform: 'tvos',
    systemVersion: __SYSTEM_VERSION__,
    tv: true,
    voice: false,
    gamepadButtons: true,
    pip: true,
    miniPlayer: true,
    appleTv: true,
    // The subtitle font it was given is still there: tvOS may clear Caches, and the page then gives it again.
    subtitleFont: __SUBTITLE_FONT__,
    player: {
      features: [
        'audio',
        'chapters',
        'stats',
        // The page writes the statistics out from the app's numbers (`player-stats`).
        'sendsStats',
        'headers',
        'upscaling',
        'anyFormat',
        'pictureInPicture',
        'miniPlayer',
        'skips',
        'controlsShown',
      ],
      options: [
        'hardware-decoding',
        'dolby-vision',
        'audio-channels',
        'dialogue-boost',
        'night-mode',
        'audio-delay',
        'dolby-digital',
        // The page's tvOS host adds hdr-subtitle-brightness itself.
      ],
    },
    torrents: true,
    usenet: true,
    hours24: __HOURS24__,
    device: __DEVICE__,
    deviceId: __DEVICE_ID__,
    send: send,
    subscribe: function (listener) {
      listeners.add(listener);
      return function () {
        listeners.delete(listener);
      };
    },
  });

  /*
   * The page's artwork workers shrink each picture on OffscreenCanvas and hand back blob URLs, but this
   * WebKit shows none under the page (the OffscreenCanvas is gone above), so a picture is an <img> at the
   * address the page made for it: one in six the app couldn't fetch once, and each a full-size original
   * where its server resizes only hosts it knows. Every picture instead loads from the app's
   * `/fit/<width>?u=<address>` (ImageFit.swift), which passes one already no wider as it is and decodes a
   * wider one at the smaller size, so the page never holds the original. Set on any `<img>`, however the
   * page sets its address. Only as the app's own page, whose scheme handler answers `/fit/`.
   */
  var FIT_IMAGES = true;
  try {
    if (FIT_IMAGES && location.protocol === 'aiostv:') {
      var fitPrefix = location.protocol + '//' + location.host + '/fit/';
      var fitted = function (value) {
        if (typeof value !== 'string' || !/^https?:\/\//i.test(value)) return value;
        try {
          var address = new URL(value);
          var width = parseInt(address.searchParams.get('maxWidth') || address.searchParams.get('fillWidth') || '', 10);
          // One whose address names no width comes through the app too, kept as it is (`full`), so
          // the artwork cache the app keeps (ArtworkCache.swift) holds every picture.
          return fitPrefix + (width > 0 ? width : 'full') + '?u=' + encodeURIComponent(value);
        } catch (error) {
          return value;
        }
      };
      var imgSrc = Object.getOwnPropertyDescriptor(HTMLImageElement.prototype, 'src');
      if (imgSrc && imgSrc.set) {
        Object.defineProperty(HTMLImageElement.prototype, 'src', {
          get: imgSrc.get,
          set: function (value) {
            imgSrc.set.call(this, fitted(value));
          },
          enumerable: imgSrc.enumerable,
          configurable: true,
        });
      }
      var setAttribute = Element.prototype.setAttribute;
      Element.prototype.setAttribute = function (name, value) {
        if (this instanceof HTMLImageElement && String(name).toLowerCase() === 'src') value = fitted(value);
        return setAttribute.call(this, name, value);
      };
      /*
       * A picture the app couldn't fetch is one it makes itself, and the poster service may be rendering
       * it fresh: the first ask is refused or too slow (a scroll asks for dozens at once). So it is asked
       * a few more times, with a growing wait (the render is on the service's disk cache by then), before
       * the original address takes over, as the page would load it without the app. Two layers only: the
       * app's copy, then the page's own address. A miss on the original reaches the page, which draws its
       * own stand-in as before.
       */
      var FIT_RETRIES = 3;
      var fitWaits = [1000, 3000, 7000];
      var fitTries = typeof WeakMap === 'function' ? new WeakMap() : null;
      /** Pictures whose app-side copy gave out and are now at the page's own address: the page handles a miss there itself. */
      var spent = typeof WeakSet === 'function' ? new WeakSet() : null;
      var dead = function (img) { return img.complete && img.naturalWidth === 0; };
      document.addEventListener(
        'error',
        function (e) {
          var img = e.target;
          if (!(img instanceof HTMLImageElement)) return;
          var at = img.getAttribute('src') || '';
          var isFit = at.indexOf(fitPrefix) === 0;
          try {
            if (isFit) {
              var tries = (fitTries && fitTries.get(img)) || 0;
              if (tries < FIT_RETRIES) {
                e.stopPropagation();
                if (fitTries) fitTries.set(img, tries + 1);
                setTimeout(function () {
                  try { setAttribute.call(img, 'src', at); } catch (error) {}
                }, fitWaits[tries]);
                return;
              }
              if (fitTries) fitTries.delete(img);
              if (spent) spent.add(img);
              var original = new URL(at).searchParams.get('u');
              if (original) {
                e.stopPropagation();
                setAttribute.call(img, 'src', original);
                return;
              }
            }
            // A miss on the original (or not ours to ask twice): React is left to handle it as it does, drawing its own stand-in.
          } catch (error) {}
        },
        true
      );
      /*
       * The watchdog behind it: every few seconds, every empty fit picture — whatever the cause, including an
       * error WebKit swallowed before the listener above could see — is asked again, four times over. Past that,
       * the page's own address, whose miss the page handles as it does. A picture already at its own address is
       * left well alone, as an image still loading (`complete` false). A row remounted gives a fresh count.
       */
      var swept = typeof WeakMap === 'function' ? new WeakMap() : null;
      var SWEEP_MS = 3000, SWEEP_TAKES = 4;
      setInterval(function () {
        var all = document.getElementsByTagName('img');
        for (var i = 0; i < all.length; i++) {
          var img = all[i];
          var at = img.getAttribute('src') || '';
          var isFit = at.indexOf(fitPrefix) === 0;
          if (!isFit) continue;
          if (spent && spent.has(img)) continue;
          if (!dead(img)) continue;
          var n = (swept && swept.get(img)) || 0;
          if (n < SWEEP_TAKES) {
            if (swept) swept.set(img, n + 1);
            try { setAttribute.call(img, 'src', at); } catch (error) {}
          } else {
            if (spent) spent.add(img);
            try {
              var original = new URL(at).searchParams.get('u');
              if (original) setAttribute.call(img, 'src', original);
            } catch (error) {}
          }
        }
      }, SWEEP_MS);
      /*
       * A fetch the page makes for a picture asks the picture's own address: saving artwork for the
       * browser's cache, or reading it to draw the artwork background's wash. The page can't read another
       * host's it (its CORS), so image-taking fetches go through the app too, at the width the address
       * asks for or kept as they are: same-origin, and the app reads it as anything it can reach.
       */
      var pageFetch = window.fetch;
      if (typeof pageFetch === 'function') {
        window.fetch = function (input, init) {
          try {
            var url = typeof input === 'string' ? input : (input && input.url) || '';
            var accept = '';
            var headers = init && init.headers;
            if (headers) {
              if (typeof headers.get === 'function') accept = headers.get('accept') || headers.get('Accept') || '';
              else if (Array.isArray(headers)) {
                for (var i = 0; i < headers.length; i++) {
                  if (String(headers[i][0]).toLowerCase() === 'accept') { accept = String(headers[i][1]); break; }
                }
              } else if (typeof headers === 'object') {
                accept = headers.Accept || headers.accept || '';
              }
            }
            if (/^https?:\/\//i.test(url) && /image\//i.test(accept)) {
              return pageFetch.call(this, fitted(url), init);
            }
          } catch (error) {}
          return pageFetch.apply(this, arguments);
        };
      }
      /*
       * The page's "Blur episodes you haven't started" blurs a spoiler's picture with
       * `filter: blur(12px)` (upstream's styles.css, `html[data-blur-spoilers]`), which WebKit draws
       * into a surface of its own at 2x, one per card. Instead, while the page would blur a picture,
       * it loads the app's blurred copy (`&blur=`, ImageFit.swift), a third as wide, and the page's
       * filter comes off that copy alone. When the blur would come off (focus on the card, or the
       * episode started or watched), the sharp copy is put back; until it arrives the blurred one
       * shows, and a sharp one that should be blurred keeps the page's filter until it's swapped, so
       * nothing shows unblurred that the page would blur. SPOILER_ART is upstream's selector for the
       * pictures it blurs.
       */
      const SPOILER_BLUR = 12;
      const SPOILER_ART =
        "html[data-blur-spoilers] :is([data-ui='episode-card'],[data-ui='episode-list-item']," +
        "[data-ui='player-episode'],[data-row='next-up'] [data-ui='wide-card']," +
        "[data-row='upcoming'] [data-ui='wide-card'],[data-row='resume'] [data-ui='wide-card']," +
        "[data-ui='calendar-entry'][data-episode]," +
        "[data-ui='calendar-day']:not(:hover,:focus-within) [data-ui='calendar-day-art'][data-episode])" +
        ":not([data-watched],[data-in-progress],[data-current],:hover,:focus-within,[data-menu-open]>*) " +
        "[data-ui='artwork']";
      const BLURRED_COPY = '&blur=';
      // A WebKit that can't read the selector leaves the page's own blur as it is.
      document.documentElement.matches(SPOILER_ART);
      const spoilerStyle = document.createElement('style');
      // Inside `:where()`, so a theme's own `!important` filter on spoiler art (a greyscale, say) wins
      // and is drawn on the blurred copy; upstream's blur, with none, still comes off it.
      spoilerStyle.textContent =
        ":where(html[data-blur-spoilers] img[data-ui='artwork'][src^='" + fitPrefix + "'][src*='" + BLURRED_COPY +
        "']){filter:none!important}";
      (document.head || document.documentElement).appendChild(spoilerStyle);
      // In the copy's own pixels, which the page asks for at its ratio: 1.5 on a 1280-wide page.
      const spoilerRadius = () => Math.round(SPOILER_BLUR * Math.min(2, screen.width / innerWidth || 1));
      let spoilersSeen = false;
      let spoilerFrame = 0;
      const matchSpoilers = () => {
        spoilerFrame = 0;
        const on = document.documentElement.hasAttribute('data-blur-spoilers');
        // Nothing to do until the setting has been on once: then copies may be left to put back.
        if (!on && !spoilersSeen) return;
        spoilersSeen = true;
        const radius = spoilerRadius();
        for (const img of document.querySelectorAll("img[data-ui='artwork']")) {
          const at = img.getAttribute('src');
          if (!at || !at.startsWith(fitPrefix)) continue;
          const blurred = at.includes(BLURRED_COPY);
          const blur = on && img.matches(SPOILER_ART);
          if (blur === blurred) continue;
          // As text, so the sharp copy's address is the page's own again, which WebKit has cached.
          setAttribute.call(img, 'src', blur ? at + BLURRED_COPY + radius : at.replace(/&blur=[^&]*/, ''));
        }
      };
      const soonSpoilers = () => {
        if (!spoilerFrame) spoilerFrame = requestAnimationFrame(matchSpoilers);
      };
      // Focus takes a card's blur off with no change to the page's markup.
      document.addEventListener('focusin', soonSpoilers, true);
      document.addEventListener('focusout', soonSpoilers, true);
      new MutationObserver(soonSpoilers).observe(document.documentElement, {
        attributes: true,
        attributeFilter: ['src', 'data-blur-spoilers', 'data-watched', 'data-in-progress', 'data-current', 'data-menu-open'],
        childList: true,
        subtree: true,
      });
    }
  } catch (error) {}

  /*
   * The page keeps every card it has shown mounted, and WebKit keeps each
   * mounted <img>'s decoded picture, so a long scroll through a catalog
   * fills WebKit's process until tvOS ends it ("ran out of memory"). A
   * picture far from the screen (cards' artwork, backdrops, logos)
   * has its picture swapped for a blank one, which lets WebKit drop the
   * decoded copy, and gets it back as it nears the screen again, from
   * WebKit's cache. A swap React made since is left alone. Measured on
   * scroll and keys, at most four times a second, and once after they stop.
   *
   * Released past three screens and back within two: a picture put back
   * within one was still being decoded as a scroll reached it, which judders.
   * Back within two, pictures come back nearest the screen first, a pass at a
   * time, and wait out a slide before the next pass: the page draws, and its
   * pictures follow, top of the screen first. A page kept away is built fresh
   * rather than trusted after a memory warning (`trim` was asked for) or five
   * minutes hidden: what the purged kept page holds can ring hollow, and a
   * fresh load is the cure the app itself uses.
   * When tvOS warns of low memory, `trim` (the app calls it, `__aioTV.trim`)
   * lets go of all but a little past where pictures come back.
   *
   * Every picture is swept, not only the cards': a backdrop is the biggest
   * one there is. A page the page keeps but doesn't draw (the home page under
   * every other, or the whole page under the player) is inert and skipped by
   * layout; its pictures are let go of wherever they sit, and come back when
   * it's drawn again, as the inert attribute comes off. The Home page keeps
   * its pictures: an address let go of there may not load again.
   */
  var BLANK = 'data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7';
  // The Home page keeps its pictures: an address let go of may not load again,
  // so a page kept away keeps its decoded pictures rather than black ones.
  var homeOf = function (el) {
    return !!(el && el.closest && el.closest('[data-page="home"]'));
  };
  var RELEASE_SCREENS = 3;
  var RESTORE_SCREENS = 2;
  var TRIM_SCREENS = 2.25;
  var SWEEP_EVERY = 250;
  var released = new WeakMap();
  var away = function (rect, size, start, end) {
    return Math.max(0, rect[start] - size, -rect[end]) / size;
  };
  /*
   * A pass fills in what's nearest the screen first, a little at a time, and
   * waits while a glide still runs: a page come back from behind another
   * draws first, and its pictures follow, top of the screen first.
   */
  var memoryWarnedAt = 0;
  var hiddenAt = 0;
  var RELOAD_AFTER_SILENT = 300000;   /* Five minutes away is long enough to build it fresh. */
  var restoreTimer = 0;
  var RESTORE_PER_PASS = 12;
  var RESTORE_EVERY = 100;
  var PAGE_SHOW_SETTLE = 280;   /* Just past the 250 ms a press slides for. */
  var soonRestore = function () {
    clearTimeout(restoreTimer);
    var now = performance.now();
    var sliding = typeof slidingUntil !== 'undefined' && typeof SLIDE_SETTLE !== 'undefined' && now < slidingUntil;
    restoreTimer = setTimeout(function () { sweep(); },
      sliding ? slidingUntil - now + SLIDE_SETTLE : RESTORE_EVERY);
  };
  var sweep = function (releaseAt) {
    releaseAt = releaseAt === undefined ? RELEASE_SCREENS : releaseAt;
    var w = window.innerWidth;
    var h = window.innerHeight;
    if (!w || !h) return;
    // Every box is read before any picture changes, so the page is laid out once, not after each swap.
    var found = [];
    var near = [];
    // The few inert boxes are looked at once, rather than every picture looking up through its ancestors.
    var hidden = new Set();
    var inerts = document.querySelectorAll('[inert]');
    for (var i = 0; i < inerts.length; i++) {
      var box = inerts[i];
      // A kept page is `invisible` and skips its content; a closed panel is inert but drawn.
      var style = getComputedStyle(box);
      if (style.visibility !== 'hidden' && style.contentVisibility !== 'hidden') continue;
      // The kept Home never goes out: a picture let go of here stays gone for good.
      if (homeOf(box)) continue;
      var imgs = box.getElementsByTagName('img');
      for (var j = 0; j < imgs.length; j++) hidden.add(imgs[j]);
    }
    var images = document.images;
    for (var k = 0; k < images.length; k++) {
      var img = images[k];
      var src = img.getAttribute('src');
      if (!src) continue;
      // The page's own inline pictures are left alone; the blank one only when the sweep put it there.
      if (src === BLANK ? !released.has(img) : src.indexOf('data:') === 0) continue;
      // Not read for its box: inside skipped content, that would lay the kept page out.
      if (hidden.has(img)) {
        found.push([img, src, Infinity]);
        continue;
      }
      var rect = img.getBoundingClientRect();
      if (!rect.width && !rect.height) {
        // Not laid out: a kept page goes, anything else (a closed menu's) is left as it is.
        if (homeOf(img)) continue;
        if (img.closest('[inert]')) found.push([img, src, Infinity]);
        continue;
      }
      found.push([img, src, Math.max(away(rect, h, 'top', 'bottom'), away(rect, w, 'left', 'right'))]);
    }
    for (var m = 0; m < found.length; m++) {
      var img2 = found[m][0], src2 = found[m][1], far = found[m][2];
      if (src2 === BLANK) {
        var real = released.get(img2);
        if (real === undefined) continue;
        if (far < RESTORE_SCREENS) near.push([img2, real, far]);
      } else if (far > releaseAt && src2.indexOf('data:') !== 0 && !homeOf(img2)) {
        released.set(img2, src2);
        img2.setAttribute('src', BLANK);
      }
    }
    // Nearest the screen first, a pass at a time: what the screen shows fills before what it doesn't.
    near.sort(function (a, b) { return a[2] - b[2]; });
    for (var n3 = 0; n3 < near.length && n3 < RESTORE_PER_PASS; n3++) {
      released.delete(near[n3][0]);
      near[n3][0].setAttribute('src', near[n3][1]);
    }
    if (near.length > RESTORE_PER_PASS) soonRestore();
  };
  /*
   * A single press slides the page for 250 ms. A sweep in the frame after the
   * press, or one landing as the slide ends, measures every card and swaps
   * pictures while it runs, so it waits until the slide is over. Presses that
   * keep a slide running still get a sweep at least once a second, for memory.
   */
  var SLIDE_SETTLE = 50;
  var SWEEP_AT_LEAST = 1000;
  var slidingUntil = 0;
  var lastSweep = 0;
  var sweepTimer = 0;
  var soonSweep = function () {
    var now = performance.now();
    var sliding = now < slidingUntil && now - lastSweep < SWEEP_AT_LEAST;
    clearTimeout(sweepTimer);
    // The trailing one catches where a scroll came to rest.
    sweepTimer = setTimeout(function () {
      lastSweep = performance.now();
      sweep();
    }, sliding ? Math.max(SWEEP_EVERY, slidingUntil - now + SLIDE_SETTLE) : SWEEP_EVERY);
    if (sliding || now - lastSweep < SWEEP_EVERY) return;
    lastSweep = now;
    // Not handed to the frame as it is, which would pass the frame's time as `releaseAt`.
    requestAnimationFrame(function () { sweep(); });
  };
  try {
    // Capture: the page and each row scroll in their own containers.
    document.addEventListener('scroll', soonSweep, { capture: true, passive: true });
  } catch (error) {}
  try {
    // A page kept out of sight, or drawn again: its pictures go, or come back.
    new MutationObserver(function (records) {
      var drawn = false, hiddenNow = false, i, rec;
      for (i = 0; i < records.length; i++) {
        rec = records[i];
        if (rec.type !== 'attributes' || !(rec.target instanceof Element)) continue;
        if (rec.target.hasAttribute('inert')) {
          // A kept page is invisible to the painter and out of the flow; a menu's inert is neither.
          var style = getComputedStyle(rec.target);
          if (style.visibility === 'hidden' || style.contentVisibility === 'hidden') hiddenNow = true;
        } else {
          drawn = true;
        }
      }
      var now = performance.now();
      if (hiddenNow) hiddenAt = now;
      if (drawn) {
        var kept = hiddenAt;
        hiddenAt = 0;
        // The memory the kept page sat in was reclaimed (trim was called), or it sat away too long to trust: built fresh.
        var purged = kept && memoryWarnedAt && memoryWarnedAt >= kept;
        var silent = kept && (now - kept) > RELOAD_AFTER_SILENT;
        if (purged || silent) {
          try { location.reload(); return; } catch (error) { /* fall back to the refill */ }
        }
        clearTimeout(restoreTimer);
        restoreTimer = setTimeout(function () { sweep(); }, PAGE_SHOW_SETTLE);
      } else {
        soonSweep();
      }
    }).observe(document.documentElement, {
      attributes: true,
      attributeFilter: ['inert'],
      subtree: true,
    });
  } catch (error) {}
  /*
   * Animations started through `animate`, watched weakly. One that ended holding its last frame
   * (`fill: forwards` or `both`) stays in WebKit's timeline with its element, and with a removed
   * element, its whole removed page: each page closed was still held, one apiece. As one's
   * element leaves the page it's cancelled, which lets the timeline let go.
   */
  var madeAnimations = [];
  var ANIMATIONS_WATCHED = 3000;
  var watchAnimation = function (animation) {
    if (animation && typeof WeakRef === 'function') {
      madeAnimations.push(new WeakRef(animation));
      if (madeAnimations.length > ANIMATIONS_WATCHED) madeAnimations.splice(0, madeAnimations.length - ANIMATIONS_WATCHED);
    }
    return animation;
  };
  /** Each animation whose element is off the page is cancelled. */
  var cancelRemovedAnimations = function () {
    var kept = 0;
    for (var r = 0; r < madeAnimations.length; r++) {
      var ref = madeAnimations[r];
      var animation = ref.deref();
      if (!animation) continue;
      madeAnimations[kept++] = ref;
      var target = animation.effect && animation.effect.target;
      if (!target || target.isConnected || animation.playState === 'idle') continue;
      try { animation.cancel(); } catch (error) {}
    }
    madeAnimations.length = kept;
  };
  var cancelTimer = 0;
  /** Soon after removals settle, so an element moved rather than removed is back by then. */
  var soonCancelRemovedAnimations = function () {
    clearTimeout(cancelTimer);
    cancelTimer = setTimeout(cancelRemovedAnimations, 500);
  };
  /*
   * Slides along a row are the page's own animations (`data-glide-layer`), the quick steps up and
   * down its scrollers: as one runs, the sweep above waits for it. Watched so one can be cancelled
   * once its row leaves the page.
   */
  try {
    var animate = Element.prototype.animate;
    Element.prototype.animate = function (keyframes, options) {
      var duration = typeof options === 'number' ? options : options && options.duration;
      var glide = this.hasAttribute && this.hasAttribute('data-glide-layer');
      if (glide && typeof duration === 'number' && duration > 0)
        slidingUntil = Math.max(slidingUntil, performance.now() + duration);
      return watchAnimation(animate.call(this, keyframes, options));
    };
  } catch (error) {}
  /*
   * The page's Casual and Cursive subtitle fonts are CSS stacks of faces tvOS doesn't have ("Comic Sans MS" and "Segoe
   * Script" first), so its previews drew both in the sans serif. The app draws those subtitles with its own (App/Fonts,
   * SIL Open Font License), which the web build carries in app-fonts/ (scripts/fetch-web.sh), under the names the page
   * asks for.
   */
  try {
    var face = function (family, file, weight, style) {
      return (
        '@font-face{font-family:"' + family + '";src:url("/app-fonts/' + file + '") format("truetype");' +
        'font-weight:' + weight + ';font-style:' + style + '}'
      );
    };
    var fonts = document.createElement('style');
    fonts.textContent =
      face('Comic Sans MS', 'ComicNeue-Regular.ttf', '100 600', 'normal') +
      face('Comic Sans MS', 'ComicNeue-Bold.ttf', '700 900', 'normal') +
      face('Comic Sans MS', 'ComicNeue-Italic.ttf', '100 600', 'italic') +
      face('Comic Sans MS', 'ComicNeue-BoldItalic.ttf', '700 900', 'italic') +
      face('Segoe Script', 'DancingScript.ttf', '400 700', 'normal');
    (document.head || document.documentElement).appendChild(fonts);
  } catch (error) {}
  /*
   * A page taken down (each `[data-page]` box, which the page never puts back) is taken apart,
   * each element off its parent, once it's still off the page a moment later. Closed pages were
   * still held, one apiece, after collections on demand, and cancelling their animations didn't
   * free them; one element held keeps its whole tree through its parent. Apart, whatever holds an
   * element keeps that element alone.
   */
  var pagesLeft = [];
  var dismantleTimer = 0;
  var dismantle = function () {
    var pages = pagesLeft;
    pagesLeft = [];
    for (var i = 0; i < pages.length; i++) {
      var page = pages[i];
      if (page.isConnected) continue;
      try {
        var elements = page.getElementsByTagName('*');
        // From the deepest up, so each comes off its parent with nothing left under it to keep.
        for (var j = elements.length - 1; j >= 0; j--) elements[j].remove();
        page.replaceChildren();
      } catch (error) {}
    }
  };
  var soonDismantle = function () {
    clearTimeout(dismantleTimer);
    dismantleTimer = setTimeout(dismantle, 500);
  };
  try {
    var parked = new WeakMap();
    var imagesIn = function (node, out) {
      if (node.nodeType !== 1) return;
      if (node.tagName === 'IMG') {
        out.push(node);
        return;
      }
      var imgs = node.getElementsByTagName('img');
      for (var j = 0; j < imgs.length; j++) out.push(imgs[j]);
    };
    new MutationObserver(function (records) {
      var left = [];
      var back = [];
      var removedAny = false;
      for (var r = 0; r < records.length; r++) {
        var record = records[r];
        if (record.removedNodes.length) removedAny = true;
        for (var i = 0; i < record.removedNodes.length; i++) imagesIn(record.removedNodes[i], left);
        for (var j = 0; j < record.addedNodes.length; j++) imagesIn(record.addedNodes[j], back);
      }
      for (var k = 0; k < back.length; k++) {
        var img = back[k];
        var src = parked.get(img);
        if (src === undefined) continue;
        parked.delete(img);
        if (img.getAttribute('src') === BLANK) img.setAttribute('src', src);
      }
      for (var m = 0; m < left.length; m++) {
        var img2 = left[m];
        if (img2.isConnected) continue;
        var src2 = img2.getAttribute('src');
        if (!src2 || src2.indexOf('data:') === 0) continue;
        parked.set(img2, src2);
        img2.setAttribute('src', BLANK);
      }
      // What was taken down may have animations holding it in WebKit's timeline.
      if (removedAny) soonCancelRemovedAnimations();
      for (var n = 0; n < records.length; n++) {
        var rec = records[n];
        for (var p = 0; p < rec.removedNodes.length; p++) {
          var node = rec.removedNodes[p];
          if (node.nodeType === 1 && node.hasAttribute('data-page')) pagesLeft.push(node);
        }
      }
      if (pagesLeft.length) soonDismantle();
    }).observe(document.documentElement, { childList: true, subtree: true });
  } catch (error) {}
  /*
   * Cards' asks to stay layers and rows of pulsing placeholders are layers of their own each, a
   * screen-sized one about 33 MB at the TV's 2x: nothing stays one but a glide layer, and the
   * placeholders hold still. The spoiler's text, which upstream blurs with `filter: blur(5px)`
   * (styles.css), is drawn as a shadow of itself instead, in its own colour, with the letters
   * clear. WebKit drew each filter into a surface of its own, sized to the text it had, and part
   * of a new synopsis showed through a hard edge where the old one's surface ended; a shadow is
   * drawn with the text, so it has no surface to go stale. Inside `:where()`, so a theme's own
   * treatment of the same text, with `!important`, still wins.
   */
  try {
    var cosmetic = document.createElement('style');
    cosmetic.textContent =
      '*:not([data-glide-layer]),*::before,*::after{will-change:auto!important}' +
      '.animate-pulse,.UI-Skeleton__root{animation:none!important}' +
      ":where(html[data-blur-spoilers] :is([data-ui='episode-card'],[data-ui='episode-list-item']," +
        "[data-ui='player-episode'],[data-row='next-up'] [data-ui='wide-card']," +
        "[data-row='upcoming'] [data-ui='wide-card'],[data-row='resume'] [data-ui='wide-card']," +
        "[data-ui='calendar-entry'][data-episode])" +
        ":not([data-watched],[data-in-progress],[data-current],:hover,:focus-within,[data-menu-open]>*) " +
        ":is([data-ui='episode-title']>span,p[data-ui='episode-title'],[data-ui='episode-synopsis']," +
        "[data-ui='wide-card-subtitle'],[data-ui='calendar-entry-subtitle']))" +
        '{filter:none!important;-webkit-text-fill-color:transparent!important;text-shadow:0 0 10px currentColor!important}';
    (document.head || document.documentElement).appendChild(cosmetic);
  } catch (error) {}

  /*
   * A picture-in-picture button in the player's bottom bar, after the page's own buttons. The page has
   * none for the apps (Android enters it on leaving the app, which tvOS doesn't allow), so the app adds
   * one while a video plays and the page's Picture-in-picture setting is on (`__aioTV.pip`). It takes
   * the look of the page's buttons, and the page's focus reaches it as any button. React leaves a node
   * it didn't make alone; when it builds the bar again, the button goes back in.
   */
  var PIP_ICON =
    '<svg xmlns="http://www.w3.org/2000/svg" width="1em" height="1em" viewBox="0 0 24 24" fill="none" ' +
    'stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">' +
    '<path d="M21 9V6a2 2 0 0 0-2-2H4a2 2 0 0 0-2 2v10c0 1.1.9 2 2 2h4"/>' +
    '<rect width="10" height="7" x="12" y="13" rx="2"/></svg>';
  // The button's name in the page's language, as the web app's own catalogs word it.
  var PIP_NAMES = {
    'en-GB': 'Picture in picture', ar: 'صورة داخل صورة', ca: "Imatge dins d'imatge", de: 'Bild-in-Bild',
    el: 'Εικόνα μέσα σε εικόνα', es: 'Imagen en imagen', fi: 'Kuva kuvassa', fr: "Image dans l'image",
    he: 'תמונה בתוך תמונה', id: 'Picture-in-picture', it: 'Picture-in-picture', ms: 'Gambar dalam gambar', nb: 'Bilde-i-bilde',
    nl: 'Beeld-in-beeld', pl: 'Obraz w obrazie', pt: 'Imagem na imagem', 'pt-BR': 'Picture-in-picture',
    ro: 'Imagine în imagine', ru: 'Картинка в картинке', sl: 'Slika v sliki', sv: 'Bild-i-bild',
    tr: 'Resim içinde resim', 'zh-Hans': '画中画',
  };
  function pipName() {
    var lang = document.documentElement.lang || 'en-GB';
    if (PIP_NAMES[lang]) return PIP_NAMES[lang];
    var base = lang.split('-')[0].toLowerCase();
    var same = Object.keys(PIP_NAMES).find(function (key) {
      return key.split('-')[0].toLowerCase() === base;
    });
    return PIP_NAMES[same || 'en-GB'];
  }
  var pipOffered = false;
  var pipButton = null;
  var pipQueued = false;
  var pipObserver = null;
  function placePip() {
    pipQueued = false;
    if (!pipOffered) {
      if (pipButton) pipButton.remove();
      return;
    }
    // The bar's last row holds play, the skips and the option buttons.
    var bar = document.querySelector('[data-ui=player-bottom-bar]');
    var row = bar && bar.lastElementChild;
    var like = row && row.querySelector('[data-ui=player-button]');
    if (!row || !like || (pipButton && pipButton.parentElement === row)) return;
    // A fresh button for each bar: one taken off the page went with its bar.
    if (pipButton && !pipButton.isConnected) pipButton = null;
    if (!pipButton) {
      pipButton = document.createElement('button');
      pipButton.type = 'button';
      pipButton.dataset.ui = 'player-button';
      pipButton.dataset.name = 'tvos-pip';
      pipButton.innerHTML = PIP_ICON;
      pipButton.addEventListener('click', function () {
        post({ type: 'tvos-pip' });
      });
    }
    pipButton.className = like.className;
    pipButton.setAttribute('aria-label', pipName());
    pipButton.title = pipName();
    row.appendChild(pipButton);
  }
  function queuePip() {
    if (pipQueued) return;
    pipQueued = true;
    requestAnimationFrame(placePip);
  }
  // Watched only while the button is offered (a video playing), not for every row the catalog mounts.
  function watchPip(on) {
    try {
      if (on && !pipObserver) {
        pipObserver = new MutationObserver(function () {
          if (pipOffered && !(pipButton && pipButton.isConnected)) queuePip();
        });
        pipObserver.observe(document.documentElement, { childList: true, subtree: true });
      } else if (!on && pipObserver) {
        pipObserver.disconnect();
        pipObserver = null;
      }
    } catch (error) {}
  }
  /*
   * The remote's extras over upstream's own TV navigation, from the WebKit app's bridge:
   * - A catalog or collection is a grid (`data-nav-wrap`), where toward the navigation from the first poster of a
   *   line wraps to the end of the line above, as text does. From a line's first poster it goes into the navigation
   *   instead, and Right (Left right to left) from there comes back to that poster.
   * - A swipe's arrows are told from a click's (`swiping`), which the app says with each (`arrow`).
   */
  var NAV_SIDE = '[data-ui="tv-rail"], [data-ui="sidebar"], [data-ui="corner-menu"]';
  /** The navigation across the top. */
  var TOP_NAV = '[data-ui="top-tabs"]';
  var OWN_KEYS =
    '[role=dialog], [role=alertdialog], [role=menu], [role=listbox], [role=slider], [role=combobox], ' +
    'input, textarea, select, [contenteditable=""], [contenteditable=true], [data-ui="player-controls"]';
  function rtl() {
    return document.documentElement.dir === 'rtl';
  }
  function towardNav() {
    return rtl() ? 'ArrowRight' : 'ArrowLeft';
  }
  function fromNav() {
    return rtl() ? 'ArrowLeft' : 'ArrowRight';
  }
  function focusNav(to) {
    to.focus({ preventScroll: true, focusVisible: true });
  }
  function shownEl(el) {
    return !!el && el.isConnected && el.getClientRects().length > 0;
  }
  /**
   * Where the navigation is entered: the page's own entry, else the one for the page a link came from (upstream's
   * `data-nav-origin`, which `data-nav-enter` names too), or its first.
   */
  function navEntry(which) {
    var nav = Array.prototype.find.call(document.querySelectorAll(which || NAV_SIDE), shownEl);
    if (!nav) return null;
    var named = nav.dataset.navEnter && nav.querySelector(nav.dataset.navEnter);
    if (shownEl(named)) return named;
    var current = nav.querySelector('[aria-current="page"]');
    if (shownEl(current)) return current;
    return Array.prototype.find.call(nav.querySelectorAll('button, a[href], [tabindex]:not([tabindex="-1"])'), shownEl) || null;
  }
  function inRow(el) {
    return (
      !!el &&
      el !== document.body &&
      !!el.closest('[data-nav-row], [data-nav-group]') &&
      !el.closest(NAV_SIDE) &&
      !el.closest(OWN_KEYS) &&
      !document.querySelector('[role=dialog][data-state=open], [role=alertdialog][data-state=open]')
    );
  }
  /** `el` is the first poster of its grid line: the poster before it sits at or past its start edge, a line up. */
  function startsGridLine(el) {
    var grid = el.closest('[data-nav-wrap]');
    if (!grid) return false;
    var backwards = getComputedStyle(grid).direction === 'rtl';
    var cell = el;
    while (cell && cell.parentElement !== grid) cell = cell.parentElement;
    if (!cell) return false;
    var at = cell.getBoundingClientRect();
    for (var prev = cell.previousElementSibling; prev; prev = prev.previousElementSibling) {
      var r = prev.getBoundingClientRect();
      if (!r.width && !r.height) continue;
      return backwards ? r.right <= at.right + 1 : r.left >= at.left - 1;
    }
    return true;
  }
  /** The poster focus left for the navigation, which the way back returns to. */
  var leftFrom = null;
  document.addEventListener('focusin', function () {
    var active = document.activeElement;
    if (leftFrom && !(active && active.closest && active.closest(NAV_SIDE))) leftFrom = null;
  });
  addEventListener(
    'keydown',
    function (event) {
      if (event.repeat) return;
      var el = document.activeElement;
      if (!el || !el.closest) return;
      if (event.key === fromNav() && leftFrom && el.closest(NAV_SIDE) && shownEl(leftFrom)) {
        var card = leftFrom;
        leftFrom = null;
        event.preventDefault();
        event.stopImmediatePropagation();
        focusNav(card);
        return;
      }
      // With the grid keyboard beside the results, that way lie its keys (the search part below).
      if (event.key === towardKeys()) return;
      if (event.key === towardNav() && inRow(el) && startsGridLine(el)) {
        var to = navEntry();
        if (!to) return;
        event.preventDefault();
        event.stopImmediatePropagation();
        leftFrom = el;
        focusNav(to);
      }
    },
    true
  );
  var swiping = false;

  /*
   * A searchable list, such as the pickers with the up and down carets (the page's Combobox, on cmdk): its search
   * field keeps focus while Up and Down move a highlight through the list, and cmdk takes OK there to pick the
   * highlighted entry, so the app, which opens its keyboard on an OK the page leaves alone, never does. As the
   * WebKit app's bridge had it: OK picks the highlighted entry, and with nothing highlighted (a search that matched
   * nothing) opens the app's keyboard; Up from the top entry opens it too, but not a held Up or presses as quick as
   * its repeats, so running up through the list stops at the top. The app's keyboard types into the field as it goes
   * (`input`, `done`).
   */
  function listField(el) {
    return (
      !!el &&
      (el.hasAttribute('aria-activedescendant') || el.hasAttribute('cmdk-input') || el.getAttribute('role') === 'combobox')
    );
  }
  function isHighlighted(item) {
    return !!item && (item.getAttribute('data-selected') === 'true' || item.getAttribute('aria-selected') === 'true');
  }
  /** The list's entries a highlight can land on, first to last. */
  function entries(el) {
    var root = el.closest('[cmdk-root]');
    if (root) {
      return Array.prototype.filter.call(root.querySelectorAll('[cmdk-item]'), function (item) {
        return item.getAttribute('aria-disabled') !== 'true' && item.getAttribute('data-disabled') !== 'true';
      });
    }
    var id = el.getAttribute('aria-controls') || el.getAttribute('aria-owns');
    var list = id && document.getElementById(id);
    return list
      ? Array.prototype.filter.call(list.querySelectorAll('[role=option]'), function (item) {
          return item.getAttribute('aria-disabled') !== 'true';
        })
      : [];
  }
  function highlightedEntry(el) {
    var id = el.getAttribute('aria-activedescendant');
    var active = id && document.getElementById(id);
    if (active) return active;
    return Array.prototype.find.call(entries(el), isHighlighted) || null;
  }
  /** Up from here leaves the list for its field: the top entry is highlighted, or the open list has nothing in it. */
  function atTop(el) {
    var all = entries(el);
    if (!all.length) return el.getAttribute('aria-expanded') === 'true';
    var current = highlightedEntry(el);
    return !current || current === all[0];
  }
  /** The field the app's keyboard types into, while it's open. */
  var editing = null;
  /** When it closed: an OK that closed it isn't one for the list, whose first result it would pick. */
  var editedAt = -1000;
  var lastListKey = 0;
  addEventListener(
    'keydown',
    function (event) {
      var el = document.activeElement;
      if (!isTextField(el)) return;
      // The Search page has its own keys for its field; they already stand for them.
      if (!listField(el) && el === findSearchField()) return;
      if (event.key === 'Enter' && (editing || performance.now() - editedAt < 300)) {
        event.preventDefault();
        event.stopImmediatePropagation();
        return;
      }
      var now = Date.now();
      var quick = event.repeat || now - lastListKey < 150;
      lastListKey = now;
      // A plain field (the sign-in form, a settings field): Enter opens the app's keyboard too.
      var opens = listField(el)
        ? (event.key === 'Enter' && !highlightedEntry(el)) || (event.key === 'ArrowUp' && !quick && atTop(el))
        : event.key === 'Enter';
      if (!opens) return;
      event.preventDefault();
      event.stopImmediatePropagation();
      if (event.repeat) return;
      editing = el;
      post({
        type: 'tvos-keyboard',
        value: el.value || '',
        label: el.getAttribute('aria-label') || el.placeholder || el.getAttribute('name') || '',
        secure: el.type === 'password',
      });
    },
    true
  );

  /*
   * The Search page's keyboard in the page (`SearchScreen`, the app's): tvOS's search keyboard embedded over the page
   * while the Search page shows. The keys type into the page's field (`input`), and its title and own field are hidden,
   * as the keys and their field stand for them, in a style that comes after a theme's.
   * - The linear keyboard runs across the top: beside the sidebar, which keeps the screen's whole height, or under the
   *   top bar. The page's content goes below the keys, and they scroll up with it (`tellScroll`), as the bar does.
   * - The grid keyboard is a column down the side: next to the sidebar, or under the top bar at the page's left. The
   *   page's content goes beside the keys, in fewer columns, and scrolls beside them. It's masked out where they are (a
   *   gradient mask), so no row sliding along shows under them.
   * The page says where its navigation leaves room (`searchPlace`), and the app where tvOS drew the keys
   * (`searchKeys`). The page's own background, artwork included, shows behind the keys.
   */
  var NOT_TEXT = ['button', 'checkbox', 'radio', 'range', 'submit', 'reset', 'color', 'file', 'image', 'hidden'];
  function isTextField(el) {
    return (
      !!el &&
      (el.tagName === 'TEXTAREA' ||
        (el.tagName === 'INPUT' && NOT_TEXT.indexOf((el.type || 'text').toLowerCase()) < 0))
    );
  }
  // React tracks the value it last set, so set it as a browser would.
  function setValue(el, value) {
    var proto = el.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
    Object.getOwnPropertyDescriptor(proto, 'value').set.call(el, value);
    el.dispatchEvent(new Event('input', { bubbles: true }));
  }

  var searchScreen = null;
  /** The Search page its field is on, and whether the app has been asked for the keys there. */
  var searchPage = null;
  var keysAsked = false;
  /** The app gave the keys up for this visit: the page's own field until Search is left. */
  var keysOff = false;
  var SEARCH_FIELD_TRIES = 40;
  var SEARCH_FIELD_WAIT = 50;
  var KEYS_PAGE_BODY = '[data-page="search"]:not([inert]) [data-ui="page-body"]';
  /*
   * Where the keys were last time, in the page's pixels: the page makes room for them as soon as it asks for them, not
   * once the app has measured them, which took a couple of seconds with the page's own field showing meanwhile. Kept
   * for each kind of navigation, as the keys go elsewhere with each.
   */
  var KEYS_SAVED = 'aiostreams-tvos-keys-bottom';
  /** How long the room is kept without the app's keys coming: then the page's own field shows again. */
  var KEYS_WAIT = 3000;
  var keysWait = null;
  function keysSavedAs() {
    return KEYS_SAVED + (topNav() ? '-top' : '');
  }
  function savedKeys() {
    try {
      var saved = JSON.parse(localStorage.getItem(keysSavedAs()));
      // A number is the linear keys' bottom, as builds before the grid keyboard kept it.
      if (typeof saved === 'number') return { layout: 'linear', bottom: saved };
      return saved && (saved.layout === 'linear' || saved.layout === 'grid') ? saved : null;
    } catch (error) {
      return null;
    }
  }
  function saveKeys(room) {
    try {
      localStorage.setItem(keysSavedAs(), JSON.stringify(room));
    } catch (error) {}
  }
  function topNav() {
    return Array.prototype.find.call(document.querySelectorAll(TOP_NAV), shownEl) || null;
  }
  function onSearchPage() {
    return location.hash.slice(1).split('?')[0] === '/search';
  }
  function findSearchField() {
    // Back to a search still hidden, with more than one kept, goes to the last of them.
    var box =
      document.querySelector('[data-page="search"]:not([inert]) [data-ui="search-input"]') ||
      Array.prototype.slice.call(document.querySelectorAll('[data-page="search"] [data-ui="search-input"]')).pop() ||
      document.querySelector('[data-ui="search-input"]');
    return box && (isTextField(box) ? box : box.querySelector('input'));
  }
  /** The user's own CSS, or the server's (upstream's theme-styles.tsx). */
  var THEMES = 'style[data-ui="custom-css"], style[data-ui="css-item"], style[data-ui="server-css"]';
  /** What a theme's bar can draw past its parts' boxes, as a frame around them, which no box tells of. */
  var THEME_FRAME = 10;
  /**
   * Where the top bar is drawn: `at` is 'top' with how far down it goes, or, where a theme moved it, 'left' or 'right' (a
   * column) with how far in from that side, or 'bottom'. By its links, as a theme can move them past the bar's own box.
   */
  function barPlace(bar) {
    var own = bar.getBoundingClientRect();
    if (!document.querySelector(THEMES)) return { at: 'top', edge: own.bottom };
    function drawn(part) {
      return !part.closest('[aria-hidden="true"]') && shownEl(part);
    }
    var links = Array.prototype.filter.call(bar.querySelectorAll('a[href], button'), drawn).map(function (link) {
      return link.getBoundingClientRect();
    });
    if (!links.length) links = [own];
    var left = Infinity, right = 0, top = Infinity, bottom = -Infinity;
    links.forEach(function (box) {
      left = Math.min(left, box.left);
      right = Math.max(right, box.right);
      top = Math.min(top, box.top);
      bottom = Math.max(bottom, box.bottom);
    });
    var wide = window.innerWidth, high = window.innerHeight;
    if (bottom - top > high / 4 && right - left < wide / 3) {
      return left + right < wide
        ? { at: 'left', edge: (own.width < wide / 3 ? Math.max(own.right, right) : right) + THEME_FRAME }
        : { at: 'right', edge: wide - (own.width < wide / 3 ? Math.min(own.left, left) : left) + THEME_FRAME };
    }
    if (top > high / 4) return { at: 'bottom', edge: 0 };
    // Not a part that runs down the screen, as a menu's own would.
    var edge = own.bottom < high / 4 ? own.bottom : 0;
    Array.prototype.forEach.call(bar.querySelectorAll('[data-ui], a[href], button'), function (part) {
      if (!drawn(part)) return;
      var box = part.getBoundingClientRect();
      if (box.height && box.bottom < high / 4) edge = Math.max(edge, box.bottom);
    });
    return { at: 'top', edge: edge + THEME_FRAME };
  }
  /** Where a theme has the top bar, or 'top'. */
  function barAt() {
    var bar = topNav();
    return bar ? barPlace(bar).at : 'top';
  }
  /** The way back to the keys from it. */
  function fromBar() {
    return { top: 'ArrowDown', bottom: 'ArrowUp', left: 'ArrowRight', right: 'ArrowLeft' }[barAt()];
  }
  /** The keys' top with no bar above them, in the screen's points: the app's `searchTop` less its `searchBelowBar`. */
  var NO_BAR_TOP = 56;
  /**
   * Where the page's navigation leaves room for the keys, in the page's pixels: from its left and right, beside a
   * sidebar, and from its top, under a top bar (0 with a sidebar). Read from where things are on screen, and never
   * under the sidebar: the page's own offsetLeft, which under WebKit is from the page's box, not the screen, put the keys over
   * the sidebar. Coming back from a title page the page slides in, so the reads repeat until two agree
   * (`openSearchScreen`).
   */
  function searchPlace() {
    var place = { nav: 'side', rtl: rtl(), left: 0, right: 0, top: 0, pageWidth: window.innerWidth };
    var body = document.querySelector(KEYS_PAGE_BODY);
    if (!body) return place;
    var left = body.getBoundingClientRect().left;
    // Beside the grid keyboard the padding is the room the bridge makes for it.
    if (keysLayout !== 'grid') {
      try {
        left += parseFloat(getComputedStyle(body).paddingLeft) || 0;
      } catch (error) {}
    }
    var right = 0;
    var bar = topNav();
    if (bar) {
      var drawn = barPlace(bar);
      if (drawn.at === (place.rtl ? 'right' : 'left')) {
        // A column where a sidebar would be: the keys go beside it.
        if (place.rtl) right = drawn.edge;
        else left = Math.max(left, drawn.edge);
      } else {
        place.nav = 'top';
        place.top = Math.round(
          drawn.at === 'top'
            ? // It scrolls with the page.
              drawn.edge + (window.scrollY || 0)
            : (NO_BAR_TOP * window.innerWidth) / 1920
        );
      }
    }
    Array.prototype.forEach.call(document.querySelectorAll('[data-ui="tv-rail"], [data-ui="corner-menu"]'), function (side) {
      // A docked rail's own box is as wide as it opens to; the sidebar around it is what it takes of the page.
      var edge = (side.closest('[data-ui="sidebar"]') || side).getBoundingClientRect();
      if (!edge.width) return;
      if (edge.left + edge.width / 2 < window.innerWidth / 2) left = Math.max(left, edge.right);
      else right = Math.max(right, window.innerWidth - edge.left);
    });
    place.left = Math.round(Math.max(0, left));
    place.right = Math.round(Math.max(0, right));
    return place;
  }
  // The keys have the remote, so the page's focus leaves its navigation (a sidebar stays open while it holds focus)
  // and its own field, which the keys stand for.
  function leaveNav() {
    var active = document.activeElement;
    if (!active || !active.closest) return;
    if (active === searchScreen || active.closest(NAV_SIDE) || active.closest(TOP_NAV)) active.blur();
  }
  /*
   * Where the remote is on the Search page while the keys show:
   * - 'keys';
   * - 'results' (Down from the linear keys, or across from the grid's last column): the keys stay, the linear ones
   *   scrolling with the page;
   * - 'sidebar' (toward it from the keys' first key, or from the results beside it): the keys fade, as it opens over them;
   * - 'tabs' (Up from the keys, or from the results beside the grid): the keys stay;
   * - 'cover', a menu or dialog over the page: the keys, which tvOS draws over the whole page, fade for any dialog,
   *   and for a menu that lies where they are; they stay for one that's clear of them, as a result's mostly is
   *   (`coverKeys`).
   * Up from the results' top row (linear) or toward the keys from their first column (grid), away from the sidebar, Down
   * from the tabs, or Back from the results or the sidebar gives it back to the keys, and the page goes to its top,
   * where they are. Away from a sidebar the results opened goes back to them instead.
   */
  var pageFocus = 'keys';
  var COVERS = '[role="dialog"], [role="alertdialog"], [role="menu"], [role="listbox"]';
  /** 'linear' or 'grid' while the keys show or are coming, and which side the grid's are on. */
  var keysLayout = null;
  var keysSide = 'left';
  /** The app has said where the keys are, so they're on screen. */
  var keysDrawn = false;
  /** The page came by Back: focus goes back to the result it left, which takes the remote once the keys are drawn. */
  var cameBack = false;
  var returning = false;
  /** What had the remote as the sidebar opened. */
  var sideFrom = 'keys';
  /** What the app was last told of who has the remote: 'menu' is a cover that's clear of the keys. */
  var owner = 'keys';
  function setPageFocus(where, onKeys) {
    var now = where === 'cover' && !onKeys ? 'menu' : where;
    if (pageFocus === where && owner === now) return;
    owner = now;
    if (where === 'sidebar') sideFrom = pageFocus;
    pageFocus = where;
    returning = false;
    toTop++;
    scrolledUp = scrolledBy();
    post({ type: 'tvos-search-owner', owner: now, up: scrolledUp, pageWidth: window.innerWidth });
  }
  /** The menu or dialog lies where the keys are on the screen. */
  function overKeys(el) {
    var r = el.getBoundingClientRect();
    if (!r.width || !r.height) return false;
    // A see-through box the size of the screen only places what's in it, or shades what's behind (the account menu's).
    if (r.left <= 0 && r.top <= 0 && r.right >= window.innerWidth && r.bottom >= window.innerHeight) {
      var paint = getComputedStyle(el).backgroundColor;
      if (!paint || paint === 'transparent' || /,\s*0\)$/.test(paint)) {
        return Array.prototype.some.call(el.children, function (child) {
          return overKeys(child);
        });
      }
    }
    if (keysLayout !== 'grid') return r.top < keysBottom - scrolledBy();
    return keysSide === 'right' ? r.right > window.innerWidth - keysEdge : r.left < keysEdge;
  }
  var DIALOGS = '[role="dialog"], [role="alertdialog"]';
  /** A dialog takes the whole page, wherever it lies; a menu only what it lies over. */
  function hidesKeys(el) {
    return el.matches(DIALOGS) || overKeys(el);
  }
  /** Whether any menu or dialog open has the keys fade: one can open from another, as a playlist's Delete does. */
  function keysCovered() {
    return Array.prototype.some.call(document.querySelectorAll(COVERS), function (el) {
      // A page's own lists aren't over it, nor are those of a page kept hidden behind.
      return !el.closest('[data-page]') && el.getClientRects().length > 0 && hidesKeys(el);
    });
  }
  var coverSeen = null;
  /**
   * Looked at once it's placed and once it has opened out, for each menu, as one can open from another. As it takes
   * focus it's still at the screen's corner, which would have the keys go and come back. A dialog has them go at once.
   */
  function coverKeys(el) {
    coverSeen = el;
    if (el.matches(DIALOGS)) setPageFocus('cover', true);
    else if (pageFocus !== 'cover') setPageFocus('cover', false);
    [50, 300].forEach(function (wait) {
      setTimeout(function () {
        if (searchScreen && pageFocus === 'cover' && coverSeen === el) setPageFocus('cover', hidesKeys(el) || keysCovered());
      }, wait);
    });
  }
  /** Goes up as a scroll to the top starts or is given up. */
  var toTop = 0;
  /** The page to its top, where the linear keys are, as the app slides them back there. */
  function scrollToTop() {
    var turn = ++toTop;
    var from = window.scrollY || 0;
    var start = performance.now();
    (function step() {
      if (turn !== toTop || !from) return;
      var t = Math.min(1, (performance.now() - start) / 250);
      window.scrollTo(0, Math.round(from * Math.pow(1 - t, 3)));
      if (t < 1) requestAnimationFrame(step);
    })();
  }
  function searchToKeys() {
    leaveNav();
    // No focus ring left on a result.
    var active = document.activeElement;
    if (active && active !== document.body && active.closest && active.closest('[data-page="search"]')) active.blur();
    // The way back out of the sidebar is the keys, not the poster it was once entered from.
    leftFrom = null;
    returning = false;
    pageFocus = 'keys';
    owner = 'keys';
    // With the page's term, which a recent search picked there changes.
    post({ type: 'tvos-search-owner', owner: 'keys', value: searchScreen ? searchScreen.value : undefined });
    if (keysLayout !== 'grid') scrollToTop();
  }
  /** Back from a title, on the result that led to it: the remote is its, and the page at its top where it fits there. */
  function landBack(el) {
    setPageFocus('results');
    keepAtTop(el);
    if (atTopFor === el) scrollToTop();
  }
  /** The first of what the search finds takes focus, once it's there, unless something else has by then. */
  function landOnResults() {
    var until = performance.now() + 5000;
    (function look() {
      if (!searchScreen || pageFocus !== 'results' || performance.now() > until) return;
      if (document.activeElement && document.activeElement !== document.body) return;
      var found = document.querySelector('[data-page="search"]:not([inert]) [data-ui="search-results"]');
      var first = searchTargets().filter(function (el) {
        return found && found.contains(el);
      })[0];
      if (!first) return void setTimeout(look, 100);
      window.scrollTo(0, 0);
      first.focus({ preventScroll: true, focusVisible: true });
      // The search picked, in the keys' field.
      postPlace({ picked: true, value: searchScreen.value || '' });
    })();
  }
  // "Clear all", which leaves nothing there to reach: back to the keys.
  document.addEventListener('click', function () {
    setTimeout(function () {
      if (!searchScreen || pageFocus !== 'results' || document.activeElement !== document.body) return;
      if (!searchTargets().length) searchToKeys();
    }, 300);
  });
  /** The arrow that goes from the results to the grid keyboard's keys; none with the linear. */
  function towardKeys() {
    if (!searchScreen || keysLayout !== 'grid') return null;
    return keysSide === 'right' ? 'ArrowRight' : 'ArrowLeft';
  }
  /*
   * What fits on the page's first screen is shown there, with the keys over or beside it, rather than where the page
   * would scroll it to, nearer the screen's middle: the linear keys scroll off as focus goes further down, and not for a
   * step along the first row, and the first row beside the grid's stays level with them, with the top bar in place.
   * `data-nav-top` says so to the page (its focus.ts), which scrolls right after the focus.
   */
  var atTopFor = null;
  function keepAtTop(el, always) {
    if (atTopFor) atTopFor.removeAttribute('data-nav-top');
    atTopFor = null;
    var page = el.closest('[data-page="search"]');
    if (!keysLayout || (!page && !always)) return;
    if (!always) {
      // A row comes into view whole, with its title.
      var box = el.closest('[data-ui="media-row"]') || el;
      if (box.getBoundingClientRect().bottom - page.getBoundingClientRect().top > window.innerHeight - 16) return;
    }
    atTopFor = el;
    el.setAttribute('data-nav-top', '');
  }
  document.addEventListener('focusin', function () {
    if (!searchScreen) return;
    var active = document.activeElement;
    if (!active || !active.closest || active === document.body) return;
    var cover = active.closest(COVERS);
    if (cover) return coverKeys(cover);
    var side = active.closest(NAV_SIDE);
    var top = active.closest(TOP_NAV);
    if (pageFocus === 'keys') {
      // Back over the keys goes to the navigation, and Back from a title to the result that led to it. Otherwise the
      // page moved focus itself, as it does each time it puts what's typed in its address: the keys keep the remote.
      if ((side || top) && performance.now() - backAt < 300) return setPageFocus(side ? 'sidebar' : 'tabs');
      // The page scrolls to that result right after, before the keys are there: not where it fits on the first screen, or
      // the page slid up and, with the keys, down again as they came.
      if (returning && !side && !top && active !== searchScreen) return keysDrawn ? landBack(active) : keepAtTop(active);
      // Not scrolled to either.
      keepAtTop(active, true);
      return active.blur();
    }
    if (active.closest('[data-page="search"]')) keepAtTop(active);
    // Into the sidebar, from the results or by the app (from the keys' first key); past the grid keyboard, only by the keys.
    if (side) return pageFocus === 'results' && towardKeys() === towardNav() ? searchToKeys() : setPageFocus('sidebar');
    if (top && pageFocus === 'results') {
      // A recent search was picked, and with it gone the page puts focus on its tab: to what it finds instead.
      if (performance.now() - lastArrow > 400) {
        active.blur();
        return landOnResults();
      }
      // The linear keys lie between the results and the tabs, unless a theme has those elsewhere.
      if (keysLayout !== 'grid' && (lastKey === 'ArrowUp' || barAt() === 'top')) return searchToKeys();
    }
    if (top) return setPageFocus('tabs');
    if (active.closest('[data-page="search"]')) setPageFocus('results');
  });
  /** From the keys into the page's navigation, if it has an entry to go to. */
  function searchNav(which, where) {
    var to = navEntry(which);
    if (!to) return;
    setPageFocus(where);
    // The top bar scrolls off with the page.
    if (where === 'tabs') window.scrollTo(0, 0);
    focusNav(to);
  }
  /** What the remote can reach on the Search page beside the keys, in the page's order: chips, then results. */
  function searchTargets() {
    var body = document.querySelector(KEYS_PAGE_BODY);
    if (!body) return [];
    return Array.prototype.filter.call(
      body.querySelectorAll('a[href], button, [tabindex]:not([tabindex="-1"]), input, select, textarea'),
      function (el) {
        var hidden = keysInert.some(function (inert) {
          return inert.contains(el);
        });
        return !hidden && !el.disabled && !el.closest('[inert]') && el.getClientRects().length > 0;
      }
    );
  }
  /*
   * Up from the results: after the page's own move, if focus stayed (the top row: the page's own field and title
   * above it are inert while the keys stand for them) or left the results, back to the keys.
   */
  function searchUpCheck(from) {
    setTimeout(function () {
      if (!searchScreen || pageFocus !== 'results') return;
      var now = document.activeElement;
      var inResults = now && now !== document.body && searchTargets().indexOf(now) >= 0;
      if (now === from || !inResults) searchToKeys();
    }, 120);
  }
  /** No other result lies between `el` and the grid keyboard's keys, on its line. */
  function besideKeys(el) {
    var toRight = towardKeys() === 'ArrowRight';
    var at = el.getBoundingClientRect();
    return !searchTargets().some(function (other) {
      if (other === el || other.contains(el) || el.contains(other)) return false;
      var r = other.getBoundingClientRect();
      var shared = Math.min(r.bottom, at.bottom) - Math.max(r.top, at.top);
      if (shared < Math.min(r.height, at.height) / 2) return false;
      var ahead = r.left + r.width / 2 - (at.left + at.width / 2);
      return toRight ? ahead > 1 : ahead < -1;
    });
  }
  /** The last arrow is a held key's repeat (`arrow`). */
  var holding = false;
  var lastArrow = -1000;
  var lastKey = '';
  /*
   * The keys' part of the remote, from the page's own key events (the app's arrows come to the page as keys), taken
   * before the page sees them: away from the sidebar, Down from the tabs, and toward the grid keyboard from the results
   * beside it all go to the keys. A held key, or a swipe's own momentum, stops at that edge rather than going past it.
   * Up in the results is checked after the page's own move.
   */
  addEventListener(
    'keydown',
    function (event) {
      if (!searchScreen || event.key.indexOf('Arrow') !== 0) return;
      var now = performance.now();
      var carried = holding || (swiping && now - lastArrow < 250);
      lastArrow = now;
      lastKey = event.key;
      var active = document.activeElement;
      if (!active || !active.closest) return;
      // The last thing there was to reach has gone.
      if (pageFocus === 'results' && active === document.body && !searchTargets().length) return searchToKeys();
      var toKeys =
        (pageFocus === 'sidebar' && sideFrom === 'keys' && event.key === fromNav() && !event.repeat && active.closest(NAV_SIDE)) ||
        (pageFocus === 'tabs' && active.closest(TOP_NAV) && event.key === fromBar()) ||
        (pageFocus === 'results' && event.key === towardKeys() && active.closest('[data-page="search"]') && besideKeys(active));
      if (toKeys) {
        event.preventDefault();
        event.stopImmediatePropagation();
        if (pageFocus !== 'results' || !carried) searchToKeys();
        return;
      }
      if (pageFocus === 'results' && event.key === 'ArrowUp' && keysLayout !== 'grid') searchUpCheck(active);
    },
    true
  );
  /*
   * The keys open once the Search page shows and where its content starts has settled: tvOS lays the keyboard out
   * once, not following its container as it moves. Read each 100 ms, up to 1.5 s, until two reads agree.
   */
  var SETTLE_EVERY = 100;
  var SETTLE_TRIES = 15;
  function postPlace(more) {
    var message = searchPlace();
    message.type = 'tvos-search-screen';
    message.open = true;
    for (var name in more) message[name] = more[name];
    post(message);
  }
  function openSearchScreen(el) {
    searchScreen = el;
    searchPage = el.closest('[data-page]');
    keysAsked = false;
    pageFocus = 'keys';
    owner = 'keys';
    returning = cameBack;
    keysDrawn = false;
    leaveNav();
    keysComing();
    var last = '';
    function settle(tries) {
      if (searchScreen !== el) return;
      var place = document.querySelector('[data-page="search"]:not([inert])') ? searchPlace() : null;
      var now = place && place.left > 0 ? [place.left, place.right, place.top].join() : '';
      if (tries < SETTLE_TRIES && (!now || now !== last)) {
        last = now;
        setTimeout(function () {
          settle(tries + 1);
        }, SETTLE_EVERY);
        return;
      }
      if (pageFocus === 'keys') leaveNav();
      keysAsked = true;
      // The result it came back to has the remote as soon as the keys are drawn, which stay unseen until then.
      var back = returning && pageFocus === 'keys' && searchTargets().indexOf(document.activeElement) >= 0;
      postPlace({ up: scrolledBy(), back: back, value: el.value || '', label: el.getAttribute('aria-label') || el.placeholder || '' });
      // Once more later, for the app to build the keys again should the content have moved after all. Not while the
      // sidebar has the remote, as it's wider open.
      setTimeout(function () {
        if (searchScreen === el && pageFocus === 'keys') postPlace({ resend: true });
      }, 1000);
      // Past this, focus coming into the results isn't the page's way back to the one it left, and the keys, scrolled
      // off with the page, have the remote.
      setTimeout(function () {
        if (searchScreen !== el || !returning) return;
        returning = false;
        if (pageFocus === 'keys' && window.scrollY > 0) searchToKeys();
      }, 3000);
    }
    settle(0);
  }
  function closeSearchScreen() {
    if (!searchScreen) return;
    searchScreen = null;
    searchPage = null;
    keysAsked = false;
    searchKeys(null);
    post({ type: 'tvos-search-screen', open: false });
  }
  /**
   * The keys that are open go on in another field. The Search tab opens a new Search page over the one shown, and Back
   * takes it off again: the app's keys stay as they are, which it says nothing of, so the page makes the same room for
   * them, and they have the remote, with that page's term. Asked for again instead, the page waited for an answer, and
   * then showed its own field under them.
   */
  function moveKeys(el) {
    var page = el.closest('[data-page]');
    var samePage = page === searchPage;
    searchScreen = el;
    searchPage = page;
    if (keysAt) keysRoom(keysAt);
    if (!samePage) searchToKeys();
  }
  function openSearchKeyboard(tries) {
    tries = tries || 0;
    if (!onSearchPage()) {
      keysOff = false;
      return closeSearchScreen();
    }
    if (keysOff) return;
    var el = findSearchField();
    if (!el || !el.isConnected) {
      // The page draws its field a moment after the address changes.
      if (tries < SEARCH_FIELD_TRIES) {
        setTimeout(function () {
          openSearchKeyboard(tries + 1);
        }, SEARCH_FIELD_WAIT);
      }
      return;
    }
    if (el === searchScreen) return;
    if (!searchScreen || !keysAsked) return openSearchScreen(el);
    // Drawn again by the page, or on another Search page, once that shows.
    if (!el.closest('[inert]')) moveKeys(el);
  }
  /** From one Search page to another, the next is drawn a moment after the address changes. */
  function followSearch() {
    if (!searchScreen) return;
    [100, 300, 700].forEach(function (wait) {
      setTimeout(function () {
        if (searchScreen) openSearchKeyboard();
      }, wait);
    });
  }
  /** The page's title and field row, hidden while the keys show, and out of the remote's reach (inert). */
  var keysInert = [];
  function setKeysInert(on) {
    keysInert.forEach(function (el) {
      el.inert = false;
    });
    keysInert = [];
    if (!on) return;
    var body = document.querySelector(KEYS_PAGE_BODY);
    if (!body) return;
    Array.prototype.forEach.call(body.children, function (el) {
      if (el.matches('[data-ui="page-title"]') || el.querySelector('[data-ui="search-input"]')) {
        el.inert = true;
        keysInert.push(el);
      }
    });
  }
  var KEYS_HIDDEN =
    '{position:absolute!important;width:1px!important;height:1px!important;margin:0!important;' +
    'padding:0!important;overflow:hidden!important;opacity:0!important;pointer-events:none!important}';
  var keysStyle = null;
  /** The room made for them (`keysRoom`). */
  var keysAt = null;
  /** The keys are asked for: room for them where they were last time, until the app's measure comes. */
  function keysComing() {
    keysRoom(savedKeys() || { layout: 'linear', bottom: 0 });
    clearTimeout(keysWait);
    keysWait = setTimeout(function () {
      if (!keysDrawn) searchKeys(null);
    }, KEYS_WAIT);
  }
  function searchKeys(geometry) {
    var root = document.documentElement;
    clearTimeout(keysWait);
    if (!geometry || !geometry.width) {
      keysDrawn = false;
      keysLayout = null;
      keysAt = null;
      if (atTopFor) atTopFor.removeAttribute('data-nav-top');
      atTopFor = null;
      delete root.dataset.tvosKeys;
      if (keysStyle) keysStyle.remove();
      setKeysInert(false);
      return;
    }
    var room = roomFor(geometry);
    if (!room) return;
    saveKeys(room);
    keysRoom(room);
    keysDrawn = true;
    // Back from a title, on the result that led to it: that has the remote, now the keys are there beside it.
    var active = document.activeElement;
    if (returning && pageFocus === 'keys' && active && searchTargets().indexOf(active) >= 0) landBack(active);
  }
  /** Between the grid keyboard and the page's content, and past the keys to where the content is masked. */
  var KEYS_GAP = 32;
  var KEYS_MASK = 8;
  /** The app measures in the screen's points; the page lays out in its own pixels. */
  function roomFor(geometry) {
    var scale = window.innerWidth / geometry.width;
    if (geometry.layout !== 'grid') return { layout: 'linear', bottom: Math.round(geometry.bottom * scale) };
    var body = document.querySelector(KEYS_PAGE_BODY);
    if (!body) return null;
    var inner = body.getBoundingClientRect();
    var outer = body.closest('[data-page="search"]').getBoundingClientRect();
    var toRight = geometry.side === 'right';
    var edge = geometry.edge * scale;
    return {
      layout: 'grid',
      side: toRight ? 'right' : 'left',
      pad: Math.max(0, Math.round(toRight ? inner.right - edge : edge - inner.left)) + KEYS_GAP,
      clip: Math.max(0, Math.round(toRight ? outer.right - edge : edge - outer.left)) + KEYS_MASK,
      across: Math.round(inner.width),
      edge: Math.round(toRight ? window.innerWidth - edge : edge),
    };
  }
  /*
   * The columns of the page's grids (upstream's card-grid.tsx, GRID_COLUMNS: by poster size, from 1024, 1280 and 1536
   * px wide), which go by the screen's width: fewer beside the grid keyboard, so posters stay about as large.
   */
  var GRID_COLUMNS = {
    poster: { small: [8, 9, 12], medium: [6, 7, 10], large: [5, 6, 8] },
    wide: { small: [5, 5, 6], medium: [4, 4, 5], large: [3, 3, 4] },
  };
  function columnRules(share) {
    var width = window.innerWidth;
    var at = width >= 1536 ? 2 : width >= 1280 ? 1 : width >= 1024 ? 0 : -1;
    if (at < 0) return '';
    var rules = '';
    Object.keys(GRID_COLUMNS).forEach(function (shape) {
      Object.keys(GRID_COLUMNS[shape]).forEach(function (size) {
        var columns = Math.max(2, Math.round(GRID_COLUMNS[shape][size][at] * share));
        rules +=
          KEYS_ON + KEYS_PAGE_BODY + ' [data-ui="card-grid"][data-shape="' + shape + '"][data-size="' + size + '"]' +
          '{grid-template-columns:repeat(' + columns + ',minmax(0,1fr))!important}';
      });
    });
    return rules;
  }
  /** The ids none has make these rules weigh more than a theme's by attributes, however many. */
  var KEYS_ON = 'html[data-tvos-keys]:not(#none#none#none) ';
  /** Where the page has it, not where a theme pinned, pushed or shifted it, which could be on the keys. */
  var IN_FLOW =
    'position:relative!important;inset:auto!important;float:none!important;transform:none!important;translate:none!important';
  /** A theme lays the page out in columns of its own (`roomRules`). */
  var themeColumns = false;
  function readThemeColumns() {
    var body = document.querySelector(KEYS_PAGE_BODY) || document.querySelector('[data-page="search"] [data-ui="page-body"]');
    themeColumns = !!body && /grid|flex/.test(getComputedStyle(body).display);
  }
  /** Clear up to `clip` px along the way it goes, and the page from there. */
  function maskFrom(way, clip) {
    return 'linear-gradient(to ' + way + ',transparent ' + clip + 'px,#000 ' + clip + 'px)';
  }
  function roomRules(room) {
    var body = KEYS_ON + KEYS_PAGE_BODY;
    var page = KEYS_ON + '[data-page="search"]:not([inert])';
    var terms = body + '>:is([data-ui="search-history"],[data-ui="search-suggestions"])';
    var rules =
      /*
       * One column, whatever a theme lays the page out in: its columns go by the page's field, which the keys stand
       * for, and under them one cut the recent searches off and put the results in the middle of the screen. With a
       * column gone, so is what a theme spaced it by, and what comes first ran into the line under the keys.
       */
      body + '{display:block!important;margin-top:0!important;' + IN_FLOW + '}' +
      body + '>*{margin-top:2rem!important;width:auto!important;max-width:none!important;' +
      'height:auto!important;max-height:none!important;' + IN_FLOW + '}' +
      // Pills in a row rather than the list a theme knows: on to the screen's edge, with room for a focused one's ring.
      terms +
      '{display:flex!important;align-items:center!important;margin-inline:-.25rem -2.5rem!important;' +
      'padding:.25rem 2.5rem .25rem .25rem!important}' +
      // Posters a theme sized by its narrower column would grow to fill the row: the page's largest at most.
      (themeColumns
        ? body + ' [data-ui="search-results"] [data-ui="media-row"][data-shape="poster"] ' +
          '[data-ui="media-row-item"][data-ui="media-row-item"][data-ui="media-row-item"]{max-width:12.5rem!important}'
        : '') +
      body + '>[data-ui="page-title"],' + body + '>div:has([data-ui="search-input"])' + KEYS_HIDDEN;
    if (room.layout === 'grid') {
      var content = Math.max(0, room.across - room.pad - 40);
      var across = maskFrom(room.side === 'right' ? 'left' : 'right', room.clip);
      return (
        rules +
        body + '{padding-top:1rem!important;padding-' + room.side + ':' + room.pad + 'px!important}' +
        // Rows slide along under the keys.
        page + '{-webkit-mask-image:' + across + '!important;mask-image:' + across + '!important}' +
        columnRules(content / Math.max(1, room.across - 40))
      );
    }
    // The page's own box starts lower under a top bar. What comes first keeps its own space above it.
    // On the way back from a title the page is still hidden behind it as the keys are asked for.
    var outer = document.querySelector('[data-page="search"]:not([inert])') || document.querySelector('[data-page="search"]');
    // From its padding, not where the content is: with none of its own yet, that starts lower by its first part's margin.
    var above = outer ? parseFloat(getComputedStyle(outer).paddingTop) || 0 : 0;
    return (
      rules +
      body + '{padding-top:' + Math.max(0, Math.round(room.bottom - above)) + 'px!important}'
    );
  }
  /** The page's title and field hidden, and its content clear of the keys (`roomFor`, in its pixels). */
  function keysRoom(room) {
    var root = document.documentElement;
    // Before the page is laid out for the keys, which hides it.
    if (!root.dataset.tvosKeys) readThemeColumns();
    keysAt = room;
    setKeysInert(true);
    keysLayout = room.layout;
    keysSide = room.side || 'left';
    keysBottom = room.bottom || 0;
    keysEdge = room.edge || 0;
    if (!keysStyle) keysStyle = document.createElement('style');
    keysStyle.textContent = roomRules(room);
    // Last in the document, after any theme's style, each time the keys come.
    (document.body || root).appendChild(keysStyle);
    root.dataset.tvosKeys = room.layout;
  }
  /*
   * The linear keys scroll with the page, which the app moves them by (`tvos-search-scroll`): how far up the page is
   * drawn, in its pixels. The page jumps to where it scrolls and glides there after (its glide.ts), so it's told each
   * frame until the page is still. Past where the keys are off the screen there's nothing more to tell.
   */
  var keysBottom = 0;
  /** How far across the screen the grid's go, from the side they're on. */
  var keysEdge = 0;
  var scrolledUp = 0;
  function scrolledBy() {
    var page = keysLayout === 'linear' ? document.querySelector('[data-page="search"]:not([inert])') : null;
    return page ? Math.round(Math.min(Math.max(0, -page.getBoundingClientRect().top), keysBottom + 100) * 2) / 2 : 0;
  }
  var stillFor = 0;
  var following = false;
  function tellScroll() {
    var up = searchScreen && keysLayout === 'linear' ? scrolledBy() : scrolledUp;
    if (up !== scrolledUp) {
      scrolledUp = up;
      stillFor = 0;
      post({ type: 'tvos-search-scroll', up: up, pageWidth: window.innerWidth });
    } else if (++stillFor > 5) {
      following = false;
      return;
    }
    requestAnimationFrame(tellScroll);
  }
  addEventListener(
    'scroll',
    function () {
      if (!searchScreen || keysLayout !== 'linear') return;
      stillFor = 0;
      if (following) return;
      following = true;
      requestAnimationFrame(tellScroll);
    },
    { passive: true, capture: true }
  );
  /*
   * The page's router (TanStack's hash history) moves between pages with history.pushState and replaceState, which
   * fire no hashchange, so both are wrapped here, before the page's scripts run; Back and Forward come as popstate.
   */
  ['pushState', 'replaceState'].forEach(function (name) {
    var original = history[name];
    if (typeof original !== 'function') return;
    history[name] = function () {
      // A page's own replace, as Search's of its term, isn't an arrival.
      if (name === 'pushState') cameBack = false;
      var result = original.apply(this, arguments);
      setTimeout(function () {
        openSearchKeyboard();
      });
      if (name === 'pushState') followSearch();
      return result;
    };
  });
  addEventListener('popstate', function () {
    cameBack = true;
    openSearchKeyboard();
    followSearch();
  });
  addEventListener('hashchange', function () {
    openSearchKeyboard();
  });
  addEventListener('load', function () {
    openSearchKeyboard();
  });

  Object.defineProperty(window, '__aioTV', {
    value: Object.freeze({
      /** An arrow from the app (RemoteInput): a click on the clickpad's edge, held or not, or a swipe's. */
      arrow: function (name, isDown, repeat, swipe) {
        swiping = !!swipe;
        holding = !!repeat;
        var code = { ArrowLeft: 37, ArrowUp: 38, ArrowRight: 39, ArrowDown: 40 }[name];
        // The player seeks by a held Left or Right: told it's held, it shows the row of pictures to stop on.
        var seeks = repeat && (code === 37 || code === 39) && !!document.querySelector('[data-ui="player-controls"]');
        function send(type) {
          (document.activeElement || document.body).dispatchEvent(
            new KeyboardEvent(type, { key: name, code: name, keyCode: code, which: code, repeat: seeks, bubbles: true, cancelable: true })
          );
        }
        try {
          // A held key's repeats are presses of their own, as a hold's steps are: the page drops about half of
          // those marked as repeats, and a swipe goes two rows at most, so a hold is the quick way down a long grid.
          if (repeat && !seeks) send('keyup');
          send(isDown ? 'keydown' : 'keyup');
        } finally {
          // The app sends a held key's next repeat only now.
          if (repeat) post({ type: 'tvos-repeated' });
        }
        // Moves that scroll by transforms alone fire no scroll event.
        soonSweep();
      },
      /** Read by the page as it handles an arrow (patches/web/0135, 0164): whether a swipe sent it. */
      swiping: function () {
        return swiping;
      },
      /** Read by the page as it scrolls for an arrow (patches/web/0184): whether it's a held one's repeat. */
      holding: function () {
        return holding;
      },
      /** Whether the player's picture-in-picture button shows. */
      pip: function (offered) {
        pipOffered = !!offered;
        watchPip(pipOffered);
        queuePip();
      },
      /** tvOS is short of memory: artwork beyond the screen and a little around it lets go of its picture. */
      trim: function () {
        memoryWarnedAt = performance.now();
        requestAnimationFrame(function () {
          sweep(TRIM_SCREENS);
        });
      },
      /** Each change on the app's keyboard: the field it opened for — a list's, or a plain one — or the Search page's. */
      input: function (value) {
        if (editing && editing.isConnected) return setValue(editing, value);
        var el = searchScreen;
        returning = false;
        // The Search page drew its field again since the keys came: into the new one.
        if (el && !el.isConnected) {
          var now = findSearchField();
          if (now) searchScreen = el = now;
        }
        if (el && el.isConnected) setValue(el, value);
      },
      /** The app's keyboard for a searchable list closed: focus back on the list's field. */
      done: function () {
        var el = editing;
        editing = null;
        editedAt = performance.now();
        if (el && el.isConnected) el.focus({ preventScroll: true, focusVisible: true });
      },
      /** Toward the sidebar from the keys' first key: it opens on the current page's entry. */
      searchSidebar: function () {
        if (!searchScreen || pageFocus !== 'keys') return;
        // Or the tabs, where a theme has them as a column there.
        if (topNav() && barAt() === (rtl() ? 'right' : 'left')) searchNav(TOP_NAV, 'tabs');
        else searchNav(NAV_SIDE, 'sidebar');
      },
      /** Up from the keys: the tabs, on the current page's. */
      searchTabs: function () {
        if (searchScreen && pageFocus === 'keys') searchNav(TOP_NAV, 'tabs');
      },
      /** Back in the page while its keys show: to the keys from the results or the sidebar; else the page's own Back. */
      searchToKeys: function () {
        if (!searchScreen || pageFocus === 'keys') return;
        if (pageFocus === 'results' || pageFocus === 'sidebar') return searchToKeys();
        // A menu closes; the tabs leave Search, as on any page.
        if (window.__aioReceive) window.__aioReceive({ type: 'back' });
      },
      /** Off the keys to the results: the first chip or result, in the page's order, if it has one. */
      searchResults: function () {
        if (!searchScreen || pageFocus !== 'keys') return;
        var first = searchTargets()[0];
        if (!first) return;
        setPageFocus('results');
        // At the page's top, so the keys stay in sight over it.
        window.scrollTo(0, 0);
        first.focus({ preventScroll: true, focusVisible: true });
      },
      /** Where the keys are (`SearchScreen`), or null as they go. */
      searchKeys: function (geometry) {
        if (searchScreen || !geometry) searchKeys(geometry);
      },
      /** The app gave the keys up: the page's own field, until Search is left. */
      searchKeysGone: function () {
        keysOff = true;
        searchScreen = null;
        searchPage = null;
        keysAsked = false;
        pageFocus = 'keys';
        searchKeys(null);
      },
      /**
       * A still of the page lies over where the keys come (`coverKeys` in the app), or went: the artwork background
       * waits for it (`patches/web/0186`), as the still keeps the old one.
       */
      keysStill: function (over) {
        window.dispatchEvent(new CustomEvent('tvos-still', { detail: !!over }));
      },
      /** The keys' Search key, where tvOS gives one: the page searches for what's typed, as Enter in its field. */
      submitSearch: function () {
        var el = searchScreen && searchScreen.isConnected ? searchScreen : findSearchField();
        if (!el) return;
        el.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', code: 'Enter', bubbles: true, cancelable: true }));
      },
    }),
  });

  /*
   * Without the artwork background, the art behind a title page and Home's hero fades out over its last 2 px (a
   * gradient mask), for GPUs that draw the art's last row past the shade over it. WebKit doesn't do that, but the
   * mask leaves the 3 rows above those 2 px unshaded, a bright line along the art's bottom; without the mask there's
   * none. With the artwork background (`data-art-wash`), that mask is the art's whole fade into the wash, and stays.
   */
  try {
    var artEdge = document.createElement('style');
    artEdge.textContent =
      "html:not([data-art-wash]) [data-ui='item-backdrop'],html:not([data-art-wash]) [data-ui='hero-art']" +
      '{-webkit-mask-image:none!important;mask-image:none!important}';
    (document.head || document.documentElement).appendChild(artEdge);
  } catch (error) {}

  /*
   * A dialog's artwork background (the versions dialog's) as tall as the screen from the dialog's top, which the dialog
   * (overflow hidden) trims: stretched to the dialog's edges (inset 0), it stopped about 50 px above the dialog's bottom
   * on the TV, though not in an older WebKit, cause not found. As tall as the screen, it reaches the bottom
   * however the dialog is laid out.
   */
  try {
    var dialogWash = document.createElement('style');
    dialogWash.textContent =
      "[data-ui='dialog'] [data-ui='art-wash']{top:0!important;bottom:auto!important;height:100vh!important}";
    (document.head || document.documentElement).appendChild(dialogWash);
  } catch (error) {}

  /*
   * A trailer behind the page (a card's, the hero's, a title page's) plays under a hole the page leaves in its
   * background (`data-video-hole`; patches/web/0185 draws the background around it, as upstream's own hole, an SVG
   * picture as a mask, left the trailer covered on the TV). While there is one the app draws the page's colour
   * behind the video (`tvos-page-color`), rather than black, for what the video leaves bare.
   */
  try {
    var holeTold = null;
    var tellHole = function () {
      var hole = document.documentElement.hasAttribute('data-video-hole');
      var color = '';
      if (hole) {
        var background = document.querySelector("[data-ui='page-background']");
        try {
          color = background ? getComputedStyle(background).backgroundColor || '' : '';
        } catch (error) {}
      }
      var now = hole ? color : null;
      if (now === holeTold) return;
      holeTold = now;
      post({ type: 'tvos-page-color', color: now });
    };
    new MutationObserver(tellHole).observe(document.documentElement, {
      attributes: true,
      attributeFilter: ['data-video-hole'],
    });
  } catch (error) {}

  /*
   * The page's Casual and Cursive subtitle fonts are CSS stacks of faces tvOS doesn't have ("Comic Sans MS" and "Segoe
   * Script" first), so its previews drew both in the sans serif. The app draws those subtitles with its own (App/Fonts,
   * SIL Open Font License), which the web build carries in app-fonts/ (scripts/fetch-web.sh), under the names the page
   * asks for.
   */
  try {
    var face = function (family, file, weight, style) {
      return (
        '@font-face{font-family:"' + family + '";src:url("/app-fonts/' + file + '") format("truetype");' +
        'font-weight:' + weight + ';font-style:' + style + '}'
      );
    };
    var fonts = document.createElement('style');
    fonts.textContent =
      face('Comic Sans MS', 'ComicNeue-Regular.ttf', '100 600', 'normal') +
      face('Comic Sans MS', 'ComicNeue-Bold.ttf', '700 900', 'normal') +
      face('Comic Sans MS', 'ComicNeue-Italic.ttf', '100 600', 'italic') +
      face('Comic Sans MS', 'ComicNeue-BoldItalic.ttf', '700 900', 'italic') +
      face('Segoe Script', 'DancingScript.ttf', '400 700', 'normal');
    (document.head || document.documentElement).appendChild(fonts);
  } catch (error) {}

  // A hook for custom CSS written for this app alone, beside the page's own `data-host`.
  try {
    document.documentElement.setAttribute('data-tvos', '');
  } catch (error) {}

  // The page's errors, for the app menu's report. JavaScriptCore's stacks don't start with the error's own words.
  function told(a) {
    return a instanceof Error ? String(a) + (a.stack ? '\n' + a.stack : '') : typeof a === 'string' ? a : JSON.stringify(a);
  }
  window.addEventListener('error', function (event) {
    post({ type: 'web-error', message: String((event && (event.message || event.error)) || 'error') });
  });
  window.addEventListener('unhandledrejection', function (event) {
    post({ type: 'web-error', message: 'unhandled: ' + told(event && event.reason) });
  });
  // Those the page catches itself and only logs, such as one React throws while drawing. The first few, and none
  // while one is being sent, as a failed send is logged too.
  var consoleError = console.error;
  var toldErrors = 0;
  var telling = false;
  console.error = function () {
    if (toldErrors < 20 && !telling) {
      toldErrors++;
      telling = true;
      try {
        var text = Array.prototype.map.call(arguments, told).join(' ');
        post({ type: 'web-error', message: 'console.error: ' + text.slice(0, 560) });
      } catch (error) {
      } finally {
        telling = false;
      }
    }
    return consoleError.apply(console, arguments);
  };

  // The page's language, for the app's own screens.
  var sentLanguage = '';
  function sendLanguage() {
    var language = document.documentElement.lang || '';
    if (!language || language === sentLanguage) return;
    sentLanguage = language;
    post({ type: 'tvos-language', language: language });
  }
  try {
    new MutationObserver(sendLanguage).observe(document.documentElement, {
      attributes: true,
      attributeFilter: ['lang'],
    });
  } catch (error) {
    // Without MutationObserver in this WebKit, the app's screens keep tvOS's language.
  }
  sendLanguage();

  // The page has the bridge: from now on it takes Back.
  post({ type: 'hello' });
})();
"""#
}
