(() => {
  let pending;
  let attempt = 0;
  window.loadGuardianMaps = (key) => {
    if (window.google?.maps?.Map) return Promise.resolve();
    if (pending) return pending;

    const callback = "guardianMapsReady" + ++attempt;
    const script = document.createElement("script");
    const params = new URLSearchParams({key, loading: "async", callback});
    script.src = "https://maps.googleapis.com/maps/api/js?" + params;
    script.async = true;
    pending = new Promise((resolve, reject) => {
      const timeout = setTimeout(fail, 10000);
      function fail() {
        clearTimeout(timeout);
        script.remove();
        delete window[callback];
        pending = null;
        reject(new Error("Google Maps could not load."));
      }
      script.onerror = fail;
      window[callback] = () => {
        if (!window.google?.maps?.Map) {
          fail();
          return;
        }
        clearTimeout(timeout);
        delete window[callback];
        resolve();
      };
      document.head.append(script);
    });
    return pending;
  };
})();
