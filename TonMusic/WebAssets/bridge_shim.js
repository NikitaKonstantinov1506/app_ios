(function () {
  if (window.AndroidPlayer) return;
  var PREFIX = '__TON_BRIDGE__';
  function call(m, a) {
    try {
      var raw = window.prompt(PREFIX + JSON.stringify({ m: m, a: a || [] }));
      if (raw === null || raw === undefined || raw === 'null') return undefined;
      try { return JSON.parse(raw); } catch (e) { return raw; }
    } catch (e) { return undefined; }
  }
  function str(v) { return v === null || v === undefined ? '' : String(v); }
  window.AndroidPlayer = {
    play: function (url, meta, start) { call('play', [str(url), str(meta), Number(start) || 0]); },
    pause: function () { call('pause', []); },
    resume: function () { call('resume', []); },
    seek: function (s) { call('seek', [Number(s) || 0]); },
    stop: function () { call('stop', []); },
    setApiBase: function (b) { call('setApiBase', [str(b)]); },
    getApiBase: function () { var r = call('getApiBase', []); return r == null ? '' : String(r); },
    openServerSettings: function () { call('openServerSettings', []); },
    prefetch: function (id) { call('prefetch', [str(id)]); },
    downloadToMusic: function (id, t, u) { call('downloadToMusic', [str(id), str(t), str(u)]); },
    listLocalMusic: function () { var r = call('listLocalMusic', []); return r == null ? '[]' : String(r); },
    updateLocalMusicTags: function (id, t, a, al) {
      var r = call('updateLocalMusicTags', [Number(id) || 0, str(t), str(a), str(al)]);
      return r == null ? 'ok' : String(r);
    },
    deleteLocalMusic: function (id) { return !!call('deleteLocalMusic', [Number(id) || 0]); },
    isPlaying: function () { return !!call('isPlaying', []); },
    getTrack: function () { var r = call('getTrack', []); return r == null ? '{}' : String(r); },
    getHeadsetAutoplay: function () { return !!call('getHeadsetAutoplay', []); },
    setHeadsetAutoplay: function (on) { call('setHeadsetAutoplay', [!!on]); },
    setPlaybackQueue: function (json) { call('setPlaybackQueue', [str(json)]); },
    setQuality: function (q) { call('setQuality', [str(q)]); },
    getQuality: function () { var r = call('getQuality', []); return r == null ? 'high' : String(r); },
    getPosition: function () { return Number(call('getPosition', []) || 0); },
    getDuration: function () { return Number(call('getDuration', []) || 0); },
    eqGetInfo: function () { var r = call('eqGetInfo', []); return r == null ? '{}' : String(r); },
    eqSetEnabled: function (on) { call('eqSetEnabled', [!!on]); },
    eqSetBand: function (i, v) { call('eqSetBand', [Number(i) || 0, Number(v) || 0]); },
    eqSetBass: function (s, on) { call('eqSetBass', [Number(s) || 0, !!on]); },
    eqSetNormalize: function (on, g) { call('eqSetNormalize', [!!on, Number(g) || 0]); },
    eqSetVirtualizer: function (on, s) { call('eqSetVirtualizer', [!!on, Number(s) || 0]); },
    eqReset: function () { call('eqReset', []); },
    startVisualizer: function () { var r = call('startVisualizer', []); return r == null ? 'no' : String(r); },
    stopVisualizer: function () { call('stopVisualizer', []); },
    isVpnActive: function () { return false; },
    openYoutubeLogin: function () { call('openYoutubeLogin', []); },
    isYoutubeLoggedIn: function () { return !!call('isYoutubeLoggedIn', []); },
    logoutYoutube: function () { call('logoutYoutube', []); },
    setCacheLimitGb: function (gb) { call('setCacheLimitGb', [Number(gb) || 2]); },
    getCacheLimitGb: function () { return Number(call('getCacheLimitGb', []) || 2); },
    listCached: function () { var r = call('listCached', []); return r == null ? '[]' : String(r); },
    removeCached: function (k) { call('removeCached', [str(k)]); },
    getCacheSizeMb: function () { return Number(call('getCacheSizeMb', []) || 0); },
    getVolume: function () { return Number(call('getVolume', []) || 0); },
    setVolume: function (v) { call('setVolume', [Number(v) || 0]); },
    getBrightness: function () { return Number(call('getBrightness', []) || 0); },
    setBrightness: function (v) { call('setBrightness', [Number(v) || 0]); },
    setSystemBars: function (c, l) { call('setSystemBars', [str(c || '#0F1115'), !!l]); }
  };
})();
