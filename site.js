// Progressive enhancements: sticky navigation border, scroll reveals and copy-to-clipboard.
(function () {
  "use strict";

  var nav = document.querySelector(".nav");
  var onScroll = function () {
    if (nav) nav.classList.toggle("is-scrolled", window.scrollY > 8);
  };
  window.addEventListener("scroll", onScroll, { passive: true });
  onScroll();

  var reveals = document.querySelectorAll(".reveal");
  if ("IntersectionObserver" in window && !window.matchMedia("(prefers-reduced-motion: reduce)").matches) {
    var observerFired = false;
    var observer = new IntersectionObserver(function (entries) {
      observerFired = true;
      entries.forEach(function (entry) {
        if (entry.isIntersecting) {
          entry.target.classList.add("is-visible");
          observer.unobserve(entry.target);
        }
      });
    }, { rootMargin: "0px 0px -10% 0px", threshold: 0.12 });
    reveals.forEach(function (element) { observer.observe(element); });
    // Some embedded or offscreen contexts never deliver intersection callbacks; never leave content hidden there.
    setTimeout(function () {
      if (!observerFired) reveals.forEach(function (element) { element.classList.add("is-visible"); });
    }, 1500);
  } else {
    reveals.forEach(function (element) { element.classList.add("is-visible"); });
  }

  document.querySelectorAll("[data-copy]").forEach(function (button) {
    button.addEventListener("click", function () {
      var text = button.getAttribute("data-copy");
      var hint = button.querySelector(".command__hint");
      var done = function () {
        button.classList.add("is-copied");
        if (hint) hint.textContent = hint.getAttribute("data-copied") || "Copied";
        setTimeout(function () {
          button.classList.remove("is-copied");
          if (hint) hint.textContent = "Copy";
        }, 1800);
      };
      if (navigator.clipboard && window.isSecureContext) {
        navigator.clipboard.writeText(text).then(done);
      } else {
        var area = document.createElement("textarea");
        area.value = text;
        area.setAttribute("readonly", "");
        area.style.position = "absolute";
        area.style.left = "-9999px";
        document.body.appendChild(area);
        area.select();
        document.execCommand("copy");
        document.body.removeChild(area);
        done();
      }
    });
  });
})();
