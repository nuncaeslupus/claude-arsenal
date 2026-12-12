# Store review rejections

- **Keyword spam (CWS "Yellow Argon").** A description that lists output
  formats, sites or features one bullet each ("PDF - ...", "Word - ...") reads
  as keyword stuffing even when it is honest. Name a few in one phrase and say
  "and more"; keep any one keyword to a handful of mentions across the whole
  description, which the store counts as a whole. A check script in the repo
  stops the regression better than a rule in prose.
- **Obfuscated code (CWS "Red Titanium").** Bundled dependencies can build
  strings such as `"java" + "script" + ":"` that the scanner flags. Alias
  unused optional dependencies away at build time instead of shipping them.
- **Permissions.** Each permission needs a one-line justification; unused
  ones are a rejection. Narrow host permissions to the subdomains you use.
- **AMO source review.** The reviewer must reproduce the bundle from the
  source zip with the stated Node and package-manager versions.
- **After a rejection** fix the listing and resubmit the same version; a new
  package is only needed when the code was the problem.
