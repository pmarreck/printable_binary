// A profile is external metadata. A tag or container does not identify it.
// @big_o {"function":"profile.validatePreserve","id":"js_preserve_validate","n":"profile code units","work":"code units checked","model":"O(n)"}
export function validatePreserve(preserve = '', options = {}) {
  if (typeof preserve !== 'string' || /[^\x20-\x7e]/.test(preserve)) {
    throw new Error('--preserve requires printable ASCII (0x20 through 0x7e)');
  }
  if (preserve === '') return preserve;
  if (options.container || options.hexlike || options.decodeAuto ||
      (options.textual && !options.untagged) || (options.untagged && !options.textual)) {
    throw new Error('--preserve requires bytewise or untagged textual input; incompatible with tags, auto, container and hexlike');
  }
  if (options.stripWhitespace && preserve.includes(' ')) {
    throw new Error('--preserve with a space is incompatible with --strip-whitespace');
  }
  return preserve;
}
