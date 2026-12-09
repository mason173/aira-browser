// Each injected probe gets a fresh set of measurements for its synchronous scan.
export const MEDIA_ELEMENT_RANKING_SCRIPT: string = `
    function collectMediaElements(root, output, depth, limit) {
      if (!root || depth > 3 || output.length >= limit) return;
      try {
        var elements = root.querySelectorAll ? root.querySelectorAll('video, audio') : [];
        for (var index = 0; index < elements.length && output.length < limit; index++) {
          output.push(elements[index]);
        }
        var frames = root.querySelectorAll ? root.querySelectorAll('iframe,frame') : [];
        for (var frameIndex = 0; frameIndex < frames.length && output.length < limit; frameIndex++) {
          try {
            var doc = frames[frameIndex].contentDocument;
            if (doc) {
              collectMediaElements(doc, output, depth + 1, limit);
            }
          } catch (e) {
          }
        }
      } catch (e) {
      }
    }

    var mediaMeasurements = new WeakMap();

    function measureMedia(el) {
      if (mediaMeasurements.has(el)) return mediaMeasurements.get(el);
      var score = 0;
      var visible = true;
      try {
        var rect = el.getBoundingClientRect ? el.getBoundingClientRect() : { width: 0, height: 0 };
        score = Math.max(0, rect.width || 0) * Math.max(0, rect.height || 0);
        var viewportWidth = window.innerWidth || document.documentElement.clientWidth || 0;
        var viewportHeight = window.innerHeight || document.documentElement.clientHeight || 0;
        visible = rect.width > 8 && rect.height > 8 &&
          rect.bottom > 0 && rect.right > 0 &&
          rect.top < viewportHeight && rect.left < viewportWidth;
      } catch (e) {
      }
      if (!el.paused && !el.ended) {
        score += 1000000;
      }
      if ((el.currentTime || 0) > 0) {
        score += 200000;
      }
      if ((el.readyState || 0) >= 2) {
        score += 100000;
      }
      if ((el.videoWidth || 0) > 0 && (el.videoHeight || 0) > 0) {
        score += 50000;
      }
      if (visible) {
        score += 10000;
      }
      var measurement = { score: score, visible: visible };
      mediaMeasurements.set(el, measurement);
      return measurement;
    }

    function collectRankedMediaElements(limit) {
      var elements = [];
      collectMediaElements(document, elements, 0, limit);
      return elements.sort(function (left, right) {
        return measureMedia(right).score - measureMedia(left).score;
      });
    }
`;
