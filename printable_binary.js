// Preserve the original entry point. Relative dependencies resolve in js/
// even on static hosts where an HTTP request follows no filesystem symlinks.
export { default } from './js/printable_binary.js';
