rec {
  allowUnsupportedSystem = true;
  allowUnfree = true;
  allowBroken = false;

  # broadcom-sta is versioned against the kernel (broadcom-sta-...-6.x.y), so a
  # pinned permittedInsecurePackages entry goes stale on every kernel bump. Allow
  # it by package name instead, matching lib.getName semantics via pname.
  permittedInsecurePackages = [
    "nodejs-16.20.2"
  ];

  allowInsecurePredicate =
    pkg:
    builtins.elem (pkg.pname or (builtins.parseDrvName pkg.name).name) [ "broadcom-sta" ]
    || builtins.elem pkg.name permittedInsecurePackages;
}
