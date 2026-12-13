// settings.ts reads document.currentScript at load time, so provide a
// script tag that looks like the adapter being served from /js/.
document.head.innerHTML =
  '<script src="http://localhost/js/json_adapter.js"></script>';
