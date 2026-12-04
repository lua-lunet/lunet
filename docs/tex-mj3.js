(function () {
  "use strict";

  var prefix = "lunet-math:";

  function decodeMath(value) {
    var binary = atob(value);
    var bytes = new Uint8Array(binary.length);
    for (var i = 0; i < binary.length; i += 1) {
      bytes[i] = binary.charCodeAt(i);
    }
    return new TextDecoder("utf-8").decode(bytes);
  }

  function renderMath() {
    var walker = document.createTreeWalker(document.body, NodeFilter.SHOW_COMMENT);
    var comments = [];
    var node;
    while ((node = walker.nextNode())) {
      if (node.nodeValue && node.nodeValue.indexOf(prefix) === 0) {
        comments.push(node);
      }
    }

    comments.forEach(function (comment) {
      var tex = decodeMath(comment.nodeValue.slice(prefix.length));
      try {
        var rendered = window.MathJax.tex2svg(tex, { display: true });
        comment.parentNode.replaceChild(rendered, comment);
      } catch (error) {
        var fallback = document.createElement("pre");
        fallback.className = "math-fallback";
        fallback.textContent = tex;
        comment.parentNode.replaceChild(fallback, comment);
      }
    });
  }

  window.MathJax = {
    tex: {
      packages: { "[+]": ["ams", "newcommand", "noundefined"] }
    },
    svg: {
      fontCache: "global"
    },
    startup: {
      typeset: false
    }
  };

  var script = document.createElement("script");
  script.src = "https://cdn.jsdelivr.net/npm/mathjax@3.2.2/es5/tex-mml-svg.js";
  script.async = true;
  script.onload = function () {
    window.MathJax.startup.promise.then(renderMath).catch(function (error) {
      console.error("MathJax failed to render documentation math:", error);
    });
  };
  script.onerror = function () {
    var walker = document.createTreeWalker(document.body, NodeFilter.SHOW_COMMENT);
    var comments = [];
    var node;
    while ((node = walker.nextNode())) {
      if (node.nodeValue && node.nodeValue.indexOf(prefix) === 0) {
        comments.push(node);
      }
    }
    comments.forEach(function (comment) {
      var fallback = document.createElement("pre");
      fallback.className = "math-fallback";
      fallback.textContent = decodeMath(comment.nodeValue.slice(prefix.length));
      comment.parentNode.replaceChild(fallback, comment);
    });
  };
  document.head.appendChild(script);
}());
