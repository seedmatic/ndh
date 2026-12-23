{
  cacheTrust,
  networkBlueprint,
  dataplan,
  # form ("baremetal" | "vm") per host, from hosts/<h>/default.nix's hostProfile. Injected
  # rather than imported here so the flake keeps owning the host tree and this file keeps
  # owning the netplan. It answers ONE question: is the darwin config named <host> the bare
  # metal itself, or a VM running on it?
  hostForms,
}:
let
  # The shared catalog merge law (group-by-key, union/throw scalars, concat list attrs) — the ONE
  # module both `netplan.segments` (key=cidr) and `datasets` (key=path) use. No duplication.
  catalogMerge = import ./merge.nix;

  # The fleet's single OS user. Read by `user` below and used as the default operator login on
  # a bare-metal — a `foreign` vz-host overrides it, since a corp machine has its own account.
  operatorUser = {
    name = "nxmatic";
    description = "Stephane Lacoin (aka nxmatic)";
    email = "stephane.lacoin@gmail.com";
  };
in
rec {
  caches = cacheTrust.caches;

  # The metalspaces' attic keys, each trusted only by the machine kinds that accepted it (see
  # catalog/private-caches.nix). Refused at evaluation when an entry breaks the schema.
  privateCaches = import ./private-caches.nix {
    atticFqdns = builtins.mapAttrs (_: bm: bm.atticFqdn) netplan.baremetal;
    inherit machines;
  } cacheTrust.privateCaches;

  # The cluster ZFS dataset LAYOUT — the storage twin of `netplan`. rke2lab (seed-master) owns the
  # tank/rke2lab/* layout and exposes it as `lib.dataplan`; ndh materialises it on the host pool via
  # zfs-disko-config.nix. ONE contributor today (the dataplan) → a direct pass-through. When ndh adds
  # host-side datasets under a shared tree, factor a SHARED merge-by-key helper (used by
  # `netplan.segments` too, keyed by cidr) rather than duplicate its union/throw law here.
  datasets = {
    pool = dataplan.pool;
    entries = catalogMerge.mergeByKey { key = "path"; } (dataplan.datasets or [ ]);
  };

  # Fleet observability toggles — the single source of truth for opt-in telemetry
  # that costs something to build/run. `bringupObserve` gates the Vector
  # build-telemetry agent/aggregator (a large, darwin-uncached Rust build): flip
  # it here to enable/disable it on every host at once. Per-host wiring
  # (aggregator vs agent `upstreamEndpoint`) stays in each host module.
  observability = {
    bringupObserve = false;
  };

  # Tailnet control-plane identity: shared tag vocabulary + ACL policy
  # (both controllers) + headscale server specifics.  See
  # catalog/tailnet/default.nix.
  tailnet = import ./tailnet;

  # The live machines the switch verbs act on (ndh-switch, fleet-switch). See catalog/machines.nix.
  machines = import ./machines.nix;

  # v2 has a single OS user; the catalog holds it directly without the
  # former per-profile wrapper. Hoisted into the `let` above so the per-baremetal entries can
  # default their operator login to it instead of restating the name.
  user = operatorUser;

  netplan =
    let
      # Per-metalspace instance segments: each metalspace owns an Incus segment + dnsmasq
      # DNS domain, advertised into the tailnet so peers resolve <inst>.<domain> via that
      # dnsmasq and reach it — including each vz-host, which answers at the far end of a static
      # /30 to its Incus host. Both bare-metals declare that /30, for two DIFFERENT reasons:
      # nikopol's Mac is off-tailnet and has no other path at all, while bioskop's Mac is
      # reachable but the instances of its metalspace are not.
      #
      # ★ The ADDRESSES ARE DERIVED, not chosen: every span is a projection of rke2lab's
      # `hostId` (bioskop 0, nikopol 1, test 2) — the same table that already generates the
      # cluster ids, the vmnet plane, the ULA mirror and the MACs. That direction is forced:
      # ndh imports rke2lab's blueprint at flake-eval time, so having rke2lab read the number
      # out of THIS catalog instead would close an eval cycle. What each host still declares is
      # only what no arithmetic can know — its name, the nature of its vz-host, and whether it
      # is fixed to the home LAN.
      #
      # This replaces an arbitrary, inverted literal pair (nikopol was 6, bioskop 7, against
      # hostId 0/1) and an island: `linkCidr` used to sit at .252, OUTSIDE the /25 it looked
      # adjacent to, in a range nothing claimed. Now the LINK is encoded in the address —
      # third-octet offset < 8 is on fabric-br, >= 8 is another link.
      #
      # SINGLE SOURCE for the vz-host package (Darwin) and the Incus host (NixOS): the /30 ends
      # and the CIDRs derive from here, never hard-coded twice. On the Tailscale SaaS controller
      # (current) the advertise + split-DNS are applied at runtime in the console; they become
      # declarative (Headscale daemon dns.split) once Headscale is the live control-plane.
      # See docs/network-topology-c4.adoc#target-carve.
      mkBaremetal =
        {
          host,
          lanAttachment,
          # Both default to the bare-metal case and are overridden only by a `foreign` vz-host,
          # whose identity genuinely differs from the machine named `host`.
          vzHostLanName ? host,
          vzHostUser ? operatorUser.name,
          # A foreign vz-host's ssh host key, read by the operator on that machine itself: it presents no
          # fleet certificate, so the vz-recover alias pins it (modules/home-manager/ssh-tailnet-hosts.nix).
          vzHostKey ? null,
        }:
        let
          hostId = networkBlueprint.hosts.${host};
          # DERIVED, not declared: the vz-host is nix-managed exactly when the darwin config
          # named `host` IS the bare metal (form = "baremetal", bioskop — which is at once bare-metal,
          # vz-host and darwin host). When that config is a VM (form = "vm", nikopol), the
          # vz-host is the physical Mac underneath it, corp-managed: a nix store, no nix-darwin,
          # no tailnet. These are the same fact, so it is read from `form` rather than restated —
          # a second copy is how they come to disagree.
          vzHostKind = if hostForms.${host} == "baremetal" then "nix-managed" else "foreign";
          # Two halves of the /20, split by LINK: the low eight /24s are the fabric-br L2, the
          # high eight are other links. Slot 0 of the low half is ndh's own infra (gateway,
          # DHCP pool, instance pins); slots 1-4 are rke2lab's per-cluster spans. Slot 8 is the
          # vz-host /30.
          bare = hostId * 16;
          link = bare + 8;
          octets = n: "172.16.${toString n}";
        in
        {
          domain = host;
          # CONSUMED from rke2lab, not re-derived. rke2lab's ClusterNetworkBlueprint.NamePlan is the
          # author of this form (`nixos.<host>`), and the dnsmasq record below plus the Incus listener
          # cert's SAN both need it. Building the string here as well would have the two agree by
          # COINCIDENCE rather than by construction — the same shape as any other duplicated
          # derivation. So it is read from `lib.networkBlueprint.hostFacts`.
          fabricFqdn = networkBlueprint.hostFacts.${host}.fabricFqdn;
          # Likewise the `<host>-nixos` hostname, which the cert's SAN carries as its primary name.
          nixosHostname = networkBlueprint.hostFacts.${host}.hostname;
          # The metalspace's cache container: its fabric name, nginx's server name and its attic API endpoint
          # (modules/nixos/attic-cache.nix).
          atticFqdn = "attic.${host}";
          # Its static fabric address: an instance pin of slot 0, top-down below nnh's collector /30
          # (.124/30 on nikopol); no DHCP, the container states it (modules/nixos/attic-cache.nix).
          atticAddress = "${octets bare}.120";
          # Served on the fabric only, in plain HTTP (the lab's rule: an endpoint the lab alone consumes is plain).
          atticEndpoint = {
            scheme = "http";
            exposure = "internal";
          };
          advertiseCidr = "${octets bare}.0/20"; # ONE tailnet route per metalspace
          netCidr = "${octets bare}.0/21"; # managed Incus net (fabric-br dnsmasq) — slots 0-7
          netGateway = "${octets bare}.1"; # Incus bridge + dnsmasq + split-DNS target
          dynamicCidr = "${octets bare}.0/27"; # DHCP pool; statics live above it (top-down)
          dhcpRange = "${octets bare}.2-${octets bare}.30"; # within the dynamic /27 (gateway .1 excluded)
          linkCidr = "${octets link}.0/30"; # static P2P link: vz-host <-> Incus host
          hostAddress = "${octets link}.1"; # <host>-nixos link end on lan-br (subnet router)
          vzHostAddress = "${octets link}.2"; # vz-host alias (dnsmasq host-record vzhost.<host>)
          # A FOREIGN vz-host's darwin guest (nikopol) runs as a VM on the corp Mac and needs
          # its OWN fabric address distinct from the corp Mac's link address, reached over a
          # separate /30 on the home-LAN L2 (bare+9).  On a nix-managed vz-host (bioskop) the
          # darwin host IS the vz-host, so no separate link exists (null).
          vmLinkCidr = if vzHostKind == "foreign" then "${octets (bare + 9)}.0/30" else null;
          vmHostAddress = if vzHostKind == "foreign" then "${octets (bare + 9)}.1" else null;
          vmGuestAddress = if vzHostKind == "foreign" then "${octets (bare + 9)}.2" else null;
          # The bare-metal's own name on the home LAN — the entry in `lan.hosts` that carries
          # its DHCP reservation. This is the OUT-OF-BAND path to it: `vzhost.<host>` resolves
          # only through the segment's dnsmasq, which is exactly what is missing on a first
          # bringup and right after the segment is renumbered. It must NOT be guessed from the
          # domain: on nikopol, `nikopol` names the vz GUEST VM, and a deploy that assumed
          # `<domain>.local` addressed that guest instead of the bare-metal.
          # The operator's login ON the vz-host: the fleet user on a nix-managed one, the corp
          # account on a foreign one. Read by the deploy app's ssh and by the vzhost ssh alias,
          # which each used to carry their own copy of the string.
          inherit
            vzHostLanName
            vzHostUser
            vzHostKey
            vzHostKind
            lanAttachment
            ;
        };

      # The residential router's LAN address, bound once: it is BOTH the LAN's default
      # gateway and the bbox admin endpoint, and it is dialled a third time as the
      # destination of the `bbox` tailnet Service.  Three spellings of one address is how
      # a renumbering leaves one of them behind.
      lanRouterAddress = "192.168.1.254";

      # The tailnet's MagicDNS suffix.  Bound once because a Tailscale SERVICE is reached
      # at `<name><tailnetDomain>` — so this string is now part of an endpoint a consumer
      # dials, not just a display detail.
      tailnetDomain = ".mammoth-skate.ts.net";

      baremetal = {
        # bioskop: the vz-host IS this darwin host — the Mac Mini is its own bare-metal, so it
        # already has a darwinConfiguration (unlike nikopol, whose vz-host is the corp Mac
        # *hosting* the `nikopol` VM). Hence `nix-managed`: its baremetal-link daemon is
        # declared in its own darwin config, so a `darwin-rebuild switch` delivers it with no
        # ssh, and the tailnet is NOT routed over the /30 — it is a tailnet member and owns its
        # own utun route, which routing 100.64/10 at the guest would hijack.
        #
        # It declares a /30 at all because the instances of its metalspace cannot reach 192.168.1.129:
        # baremetal-nat masquerades only PUBLIC-bound egress (the LAN is in its exclusion set)
        # and the home LAN has no return route to this segment. The Mac KEEPS its LAN address;
        # the alias is additional.
        bioskop = mkBaremetal {
          host = "bioskop";
          lanAttachment = "fixed"; # Mac Mini, permanently on the home LAN — so it can advertise the `bbox` Service
        };
        # nikopol: the vz-host is a CORPORATE Mac with a nix store but no nix-darwin and no tailnet, so
        # the /30 is its ONLY path in and its daemon must be shipped over ssh — both consequences of
        # `foreign`.
        #
        # No `staticHosts`: the host-records for nnh's pinned collector instances used to be
        # hand-copied here, duplicating values nnh ALREADY publishes on the /30 it owns (in its
        # lib.networkBlueprint.segments). The consumer derives them from the merged segments
        # contained in `netCidr` — see modules/nixos/baremetal-segment.nix. An instance's pins
        # therefore reach dnsmasq without this catalog being edited, which is the point: two
        # copies of an address is how they come to disagree.
        nikopol = mkBaremetal {
          host = "nikopol";
          vzHostLanName = "nikopol-vzhost"; # lan.hosts.nikopol-vzhost — the corp Mac, NOT the `nikopol` VM
          vzHostUser = "stephane.lacoin"; # the corp account; the Mac is not on the fleet's user
          lanAttachment = "roaming"; # itinerant (runs on the corp MacBook) — off-LAN as often as on it
          vzHostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIEISa2HviJMjhjTkDoQt7nTVLvqyGG6iARGFbpuwRrR"; # read locally, 2026-10-17
        };
      };

      lan = {
        cidr = "192.168.1.0/24";
        domain = ".lan";
        gateway = lanRouterAddress;

        # LAN-side authorities (routers, APs, anything that owns part of
        # the LAN's behaviour).  Non-secret metadata only; the matching
        # admin credential lives sops-encrypted in `.secrets` under the
        # same key (e.g. `lan.mammoth-skate.password`).
        routers = {
          mammoth-skate = {
            # Bouygues Bbox residential router, primary LAN gateway and
            # DHCP server.  Drives:
            #   - DHCP leases + static reservations (see `hosts` below)
            #   - WAN port forwards (see `netplan.wan.portForwards`)
            #   - DDNS publication (see `netplan.wan.ddnsHostname`)
            address = lanRouterAddress;
            # Reached through the `bbox` tailnet Service (see netplan.tailnet.services),
            # NOT at `https://mabbox.bytel.fr` over a routed `192.168.1.0/24`.  The
            # vendor name resolves publicly to this private address, so it only ever
            # worked from a peer that had the LAN route installed — which is the very
            # thing that caused the 2026-09-27 outage.  A Service needs no route.
            # TLS is unverified either way (`bbox-reconcile` dials with `curl -k`), so
            # the raw TCP passthrough changes nothing but the hostname composed.
            adminUrl = "https://bbox${tailnetDomain}";
            # API-shape reference: docs/bbox-api.adoc
            kind = "bbox";
          };
        };

        # Static DHCP reservations on `mammoth-skate`.  Source of truth
        # for the catalog; reconciled against the bbox via the
        # `bbox-reconcile` script which reads /api/v1/dhcp/clients and
        # diffs against this map.
        #
        # Tailnet-side DNS for these hosts (when relevant) lives in
        # `tailnet.hosts` below — that's the input to headscale's
        # `dns.extra_records` and the only DNS surface that exists today.
        # The previous `.test` zone served by per-host dnsmasq has been
        # retired (see commits 98c4d9c7+).
        #
        # Schema:
        #   mac    — primary key for bbox reconciliation
        #   ip     — static reservation IP (LAN, not tailnet)
        #   kind   — role for downstream consumers; values:
        #              darwin-host  → top-level RDP-able Mac
        #              nixos        → NixOS guest VM
        #              rke2         → RKE2 cluster member (requires `role`)
        #              wifi-iface   → wifi NIC
        #              vz-host      → corporate bare-metal Mac / its VZ bridge
        #              media        → home A/V device (audio, TV, chromecast)
        #   ownership — who the machine belongs to: `personal` (default) or
        #            `corporate`.  A label for downstream flow attribution (nnh);
        #            orthogonal to reconciliation — ndh reconciles both.
        #   parent — top-level host this entry belongs under (omitted for
        #            top-level hosts themselves).
        #   role   — local label within `kind` (only used by `kind=rke2`
        #            today: master / peer{1,2,3} / worker{1,2}).
        hosts = {
          # bioskop: bare-metal Mac (the daily driver), top-level.
          bioskop = {
            mac = "00:30:93:1d:0e:48";
            ip = "192.168.1.129";
            kind = "darwin-host";
            ownership = "personal";
          };
          bioskop-wifi = {
            mac = "ca:f1:1a:ef:69:9f";
            ip = "192.168.1.158";
            kind = "wifi-iface";
            parent = "bioskop";
            ownership = "personal";
          };
          bioskop-nixos = {
            mac = "10:66:6a:4c:27:01";
            ip = "192.168.1.130";
            kind = "nixos";
            parent = "bioskop";
            ownership = "personal";
          };

          # nikopol: a Tart/VZ macOS guest (the catalog Mac), top-level — the
          # personal environment running on the corporate bare metal (`vz-host`
          # entries below).
          nikopol = {
            mac = "86:b7:a1:96:1a:9f";
            ip = "192.168.1.33";
            kind = "darwin-host";
            ownership = "personal";
          };
          nikopol-nixos = {
            mac = "10:66:6a:4c:d6:01";
            ip = "192.168.1.34";
            kind = "nixos";
            parent = "nikopol";
            ownership = "personal";
          };

          # kiwi: iMac8,1 (Intel Core 2 Duo, 2008) running NixOS on external USB disk.
          # Standalone machine on the LAN, not part of the fabric. Bootstrapped via
          # netboot from bioskop-nixos.  Two interfaces: ens5 (Ethernet) and
          # wlan0 (Wi-Fi, b43/Broadcom 4321).  Both get a static DHCP
          # reservation on the bbox.
          kiwi = {
            mac = "00:22:41:2d:98:66";
            ip = "192.168.1.160";
            kind = "nixos";
            ownership = "personal";
          };
          kiwi-wifi = {
            mac = "82:86:3f:80:39:b2";
            ip = "192.168.1.161";
            kind = "wifi-iface";
            parent = "kiwi";
            ownership = "personal";
          };

          # vz — the corporate bare-metal Mac hosting the nikopol Tart VM.
          # Its en0 now runs a fixed private Wi-Fi address, so that single NIC
          # carries the bbox reservation at .65; the former separate VZ-bridge
          # entry (mac 84:2f:57:d4:36:be) is retired — that MAC is no longer
          # present on the host.  `corporate`: the hardware + its DHCP are
          # company-governed, but we keep the reservation declared so
          # addressing stays predictive (and portable if the provider
          # changes); ndh reconciles it like any other host.
          nikopol-vzhost = {
            mac = "4a:04:df:ff:a8:de";
            ip = "192.168.1.65";
            kind = "vz-host";
            ownership = "corporate";
          };

          # Home A/V devices — reserved so their addresses stay predictive.
          # Previously hand-managed and filtered out via
          # lan-ignored-reservations.yaml; now first-class + reconciled.
          zecoute = {
            mac = "00:22:6c:1b:8c:08";
            ip = "192.168.1.5";
            kind = "media";
            ownership = "personal";
          };
          huematic = {
            mac = "00:17:88:2b:22:0d";
            ip = "192.168.1.6";
            kind = "media";
            ownership = "personal";
          };
          pop-screen = {
            mac = "68:fc:ca:31:4d:be";
            ip = "192.168.1.7";
            kind = "media";
            ownership = "personal";
          };
          vertdegris = {
            mac = "00:10:83:08:fe:c6";
            ip = "192.168.1.8";
            kind = "media";
            ownership = "personal";
          };
          pop-cast = {
            mac = "a4:77:33:ee:9e:1e";
            ip = "192.168.1.12";
            kind = "media";
            ownership = "personal";
          };

          # RKE2 cluster members are NOT here any more, and their absence is the point.
          #
          # This block projected one `kind = "rke2"` bbox reservation per cluster node, taking
          # `macs.lan` + `ips.lanHost` from rke2lab's blueprint so the two stayed in lockstep. rke2lab
          # then moved its nodes off the home LAN into the fabric (rke2lab `e020654a1`): it emits no
          # span on this network at all, so there is nothing here to reserve for it, and `ips.lanHost`
          # no longer exists — which is what made the removal LOUD rather than silent when the input
          # was bumped.
          #
          # Their reservations did not disappear, they changed authority: the bare-metal's own dnsmasq
          # serves them now, derived from the fabric segments rke2lab publishes (see
          # modules/nixos/baremetal-segment.nix, which reads `netplan.segments` by containment). So
          # the bbox keeps the physical inventory above and loses ~12 rows it never had title to.
          #
          # ⚠️ Only nodes whose MAC the blueprint PREDICTS carry a reservation there — a CAPN node's
          # hwaddr is minted by the provider, so it draws from the dynamic pool and is found by name.
          # That distinction is rke2lab's `fabricMacIsPredictable`, and it is why the fabric segments
          # carry `hosts` for management clusters only.
        };
      };
    in
    {
      # The home LAN (defined in the `let` above, so the per-metalspace segments can read its
      # reservations): one source for the bbox reconciler and the split-DNS records.
      lan = lan;

      # Network SEGMENTS for flow attribution — the single source nnh (the netflow
      # collector) derives its NetName + AS labelling from, replacing its hardcoded
      # `selfBase`/`gatewayNetworks`.  ndh owns the HOME spans (asn 65000); the
      # cluster spans (65010/65020) are projected from rke2lab's blueprint
      # (`networkBlueprint.segments`) and unioned in.  Akvorado merges
      # most-specific-prefix-wins, so the broad home fallbacks coexist with the finer
      # cluster /27s.  The Bouygues delegated IPv6 /64 is deliberately ABSENT — it is
      # ISP-assigned/dynamic, resolved live by nnh, not committed.
      #
      # Uniform shape (shared with rke2lab): every segment is the attribution triple
      # `{cidr, name, asn}` plus, WHEN ndh runs that network's gateway/DNS, the
      # managed-network facts — `gateway`, a DNS `domain`, and the static `hosts`
      # reservations (`{name, ip}`, plus `mac` for a MAC-known dhcp-host).  A pure
      # attribution span carries just the triple.  `dhcp` (a range string, as on
      # rke2lab's cluster nets) is omitted here: fabric-br runs auto-range DHCP with no
      # range pinned in the catalog — same rule as omitting `domain` when there is no
      # DNS zone.  The per-baremetal `-net /25` carries the rich facts; the `-link
      # /30` and the /12 supernet stay attribution-only.
      segments =
        # cidr is the attribution key; same-cidr segments collapse via the shared merge law
        # (catalog/merge.nix): union scalars where a key is defined once, throw LOUD on a genuine
        # clash, concat the `hosts` reservations — so a rich ndh segment (domain/gateway) is not
        # clobbered by a host-only contribution (e.g. nnh's inlet/outlet mirroring ndh's cidr).
        catalogMerge.mergeByKey
          {
            key = "cidr";
            listAttrs = [ "hosts" ];
          }
          (
            [
              {
                cidr = "192.168.1.0/24";
                name = "home";
                asn = 65000;
              }
              {
                cidr = "192.168.1.0/27";
                name = "home-dynamic";
                asn = 65000;
              }
              {
                cidr = "100.64.0.0/10";
                name = "tailnet";
                asn = 65000;
              }
              {
                cidr = "10.0.0.0/8";
                name = "home";
                asn = 65000;
              }
              # 172.16.0.0/12 is reserved for per-METALSPACE instance segments.  Each metalspace
              # (nikopol today; bioskop later) owns a slice with an Incus segment + dnsmasq
              # DNS domain + a subnet route advertised into the tailnet, so peers resolve
              # <inst>.<domain> and reach it — including the off-tailnet corp Mac vzhost.nikopol,
              # reached over a static /30 via its Incus host (nikopol-nixos).  The per-host
              # sub-prefixes (net /25 + link /30) are DERIVED from `baremetal` (below the `++`),
              # single-sourced.  nnh attributes flows most-specific-prefix-wins.
              {
                cidr = "172.16.0.0/12";
                name = "baremetal";
                asn = 65000;
              }
              {
                cidr = "192.168.0.0/16";
                name = "home";
                asn = 65000;
              }
              # The point-to-point NetBoot link between bioskop (BSDP/DHCP/TFTP server) and kiwi's
              # Ethernet port. The addresses live here so the netboot server, the UKI's netconsole
              # and the reservations never restate them.
              {
                cidr = "172.32.0.0/24";
                name = "kiwi-netboot";
                asn = 65000;
                gateway = "172.32.0.1";
                hosts = [
                  {
                    name = "bioskop-netboot";
                    ip = "172.32.0.1";
                  }
                  {
                    name = "kiwi-netboot";
                    ip = "172.32.0.10";
                    # The same Ethernet port as kiwi's LAN reservation: one MAC, declared there.
                    mac = lan.hosts.kiwi.mac;
                  }
                ];
              }
              {
                cidr = "169.254.0.0/16";
                name = "home";
                asn = 65000;
              }
              {
                cidr = "fc00::/7";
                name = "home";
                asn = 65000;
              }
              {
                cidr = "fe80::/10";
                name = "home";
                asn = 65000;
              }
            ]
            ++ (builtins.concatMap (
              bm:
              [
                # The managed /25 (Incus fabric-br + dnsmasq): gateway, the `.<domain>` DNS
                # zone, and two static host-records for the two off-DHCP endpoints (neither
                # carries a `mac`, neither is a dnsmasq DHCP client).  DHCP clients (the nnh
                # collector, other instances) auto-register in the zone and are NOT catalog hosts.
                {
                  cidr = bm.netCidr;
                  name = "${bm.domain}-baremetal-net";
                  asn = 65000;
                  gateway = bm.netGateway;
                  domain = bm.domain;
                  hosts = [
                    # The vz-host: a corp Mac at a /30 address, or an on-tailnet bare-metal at
                    # its LAN address.
                    {
                      name = "vzhost.${bm.domain}";
                      ip = bm.vzHostAddress;
                    }
                    # The NixOS hypervisor itself, at the bridge gateway it owns.  This is the ONE
                    # name form rke2lab derives for an infra host, and the record is what makes it
                    # resolvable: the answering authority is the host that owns the network, so the
                    # name holds for every audience over the tailnet split-DNS — unlike a `.lan`
                    # name, which only answers while that host sits on the home LAN.  Its incus
                    # daemon already listens here.
                    {
                      name = bm.fabricFqdn;
                      ip = bm.netGateway;
                    }
                    # The metalspace's cache container, by its fabric name.
                    {
                      name = bm.atticFqdn;
                      ip = bm.atticAddress;
                    }
                    # The metalspace's darwin host is named in the fabric zone by
                    # baremetal-segment.nix (at its fabric address, see modules/nixos/baremetal-segment.nix),
                    # not here: its home-LAN reservation is an out-of-band path, and the fabric
                    # address is the one instances of this metalspace can actually reach.  Keeping it
                    # out of the segment host list also keeps nnh flow attribution from treating the
                    # Mac as an instance pin on the managed net.
                  ];
                }
              ]
              # The dynamic sub-segment: the bottom /27 of the /25 is the DHCP pool
              # (fabric-br's ipv4.dhcp.ranges below); static reservations live ABOVE it,
              # filled top-down (nnh's collector /30 comes in via the blueprint union).
              # Optional per-baremetal.  (Catalog is lib-free — plain `if`.)
              ++ (
                if bm ? dynamicCidr then
                  [
                    {
                      cidr = bm.dynamicCidr;
                      name = "${bm.domain}-baremetal-dynamic";
                      asn = 65000;
                    }
                  ]
                else
                  [ ]
              )
              # The static /30 link exists only for a vz-host that can't join the tailnet
              # (the corporate Mac); on-tailnet bare-metals declare no `linkCidr`.  It is an
              # attribution-only span (the P2P transport; the dnsmasq that registers the
              # vz-host lives on the /25 above).  (Catalog is lib-free — plain `if`, not
              # `lib.optionals`.)
              ++ (
                if bm ? linkCidr then
                  [
                    {
                      cidr = bm.linkCidr;
                      name = "${bm.domain}-baremetal-link";
                      asn = 65000;
                    }
                  ]
                else
                  [ ]
              )
              # A FOREIGN vz-host's darwin guest gets its own /30 link (bare+9) distinct from
              # the corp Mac's link.  Attribution-only span, like linkCidr above.
              ++ (
                if (bm ? vmLinkCidr) && (bm.vmLinkCidr or null) != null then
                  [
                    {
                      cidr = bm.vmLinkCidr;
                      name = "${bm.domain}-baremetal-vm-link";
                      asn = 65000;
                    }
                  ]
                else
                  [ ]
              )
            ) (builtins.attrValues baremetal))
            ++ (networkBlueprint.segments or [ ])
          );

      # asn → canonical AS name (the `asns` dictionary nnh names its ASes with).
      # Cluster ASNs (65010/65020) come from the blueprint; home (65000) is ndh's.
      asns = (networkBlueprint.asns or { }) // {
        "65000" = "home";
      };

      # Per-metalspace instance segments (defined in the `let` above) — the single source
      # the Darwin corp-Mac package and the NixOS Incus host derive addresses from.
      baremetal = baremetal;

      tailnet = {
        cidr = "100.64.0.0/10";
        domain = tailnetDomain;

        # Tailnet members and the structured-name service prefixes each
        # exposes.  Consumed by modules/{darwin,nixos}/headscale-daemon.nix
        # to render headscale `dns.extra_records` as CNAME entries:
        # `<service>.<host>.mammoth-skate.ts.net` → `<host>.mammoth-skate.ts.net`.
        #
        # MagicDNS already provides the bare-host A record
        # (`<host>.mammoth-skate.ts.net` → tailnet IP), so the CNAME
        # chain ends at MagicDNS — no hardcoded IPs in the catalog.
        # Tailscaled (patched, see overlays/tailscale.nix) chases the
        # CNAME locally and emits one CNAME RR ahead of the resolved A
        # in the answer.
        #
        # `vzhost.<host>` is intentionally absent from this DNS section, for
        # BOTH bare-metals.  The name resolves via the per-metalspace split-DNS
        # zone (the segment's dnsmasq host-record) and is reached over the
        # advertised subnet route, never via tailnet DNS.  For nikopol it could
        # not be otherwise — the corp-managed Mac can't be a tailnet member (VPN
        # binaries not allowed), so a tailnet record would have nothing to
        # resolve to; that host also carries the one SSH alias, `vzhostNikopolAlias`
        # in modules/home-manager/ssh-tailnet-hosts.nix.  bioskop's Mac IS a tailnet
        # member, so its `vzhost.bioskop` record exists for the instances of its metalspace — it denotes
        # the segment address 172.16.8.2, the only one they can reach — and needs
        # no SSH alias, since an operator reaches that Mac as `bioskop`.
        hosts = {
          bioskop = {
            serviceNames = [
              "darwin"
              "ssh-host"
              # Phase A bootstrap: the headscale primary lives on
              # bioskop, so `headscale.bioskop.<zone>` resolves to the
              # bare-metal Mac itself.  Phase B (cluster) will move this
              # alias onto the RKE2 ingress.
              "headscale"
            ];
          };
          nikopol = {
            serviceNames = [
              "darwin"
              "ssh-host"
            ];
          };
        };

        # Tailscale SERVICES (GA 2026-01) — a different object from `serviceNames`
        # above, which are per-host CNAME prefixes for the (hibernating) headscale
        # resolver.  A Service is tailnet-level: its own virtual IP and name, one or
        # more ADVERTISERS, and a destination that may be REMOTE to the advertiser.
        #
        # Why these and not subnet routes: a service's virtual IP is accepted by every
        # client REGARDLESS of `--accept-routes`, so nothing installs a route.  That is
        # what lets the home LAN stop being routed at all — advertising `lan.cidr` cost
        # an outage on 2026-09-27 by displacing an accepter's own connected route, and
        # no ACL scoping makes it safe (see modules/nixos/baremetal-segment.nix and
        # docs/network-topology-c4.adoc#authorisation).
        #
        # `endpoints` maps `<proto>:<port>` on the service to the destination the
        # advertiser dials.  ★ EVERY advertiser of a service must be able to reach that
        # destination, with no exception: tailscale picks one, so an advertiser that is
        # merely reachable — rather than able — is a black hole for the clients routed to
        # it.  That is why each screen is advertised only by the machine it belongs to,
        # and why `bbox` is restricted to the LAN-FIXED bare-metal.
        services = {
          # The residential router's admin API.  This is what replaces routing
          # `192.168.1.0/24`: the bbox was the ONLY device on that LAN any code needed
          # (rke2lab's DHCP-reservation contact was delegated here when it switched to
          # dynamic addresses).  TLS is NOT terminated here — `bbox-reconcile` already
          # dials with `curl -k`, so a raw TCP passthrough keeps the client unchanged
          # apart from the hostname it composes.
          bbox = {
            # ★ SINGLE OWNER: the host that holds the REAL route to a resource is the one
            # that serves it.  Derived, not listed — whoever is LAN-FIXED advertises the
            # bbox, so the reason is stated rather than the name.
            #
            # ⚠️ Deliberately NOT the `-nixos` guests, though they hold a home-LAN DHCP
            # lease and could reach the router today.  An advertiser that is UP but cannot
            # reach the destination is a BLACK HOLE for whichever clients tailscale routes
            # to it — the defect removed from the per-cluster `Connector` on 2026-09-27.
            # And a guest's LAN presence is the fragile half: the lease is served BY the
            # bbox, so its path depends on the very thing it would front, and the guest is
            # routinely factory-reset.  `lanAttachment` is a property of the BARE-METAL,
            # which is the part that is actually permanent.
            advertisers = builtins.filter (h: baremetal.${h}.lanAttachment == "fixed") (
              builtins.attrNames baremetal
            );
            endpoints = {
              "tcp:443" = "tcp://${lanRouterAddress}:443";
            };
            ip = [ "tcp:443" ];
            # The vendor's own TLS, passed through: not ours to strip.
            exposure = "internal";
            inherentTls = true;
          };
          # One screen per machine, so the operator reaches any of them by the same kind
          # of name from anywhere.  Today they are reached by two DIFFERENT mechanisms —
          # a MagicDNS host name for the tailnet members, a fabric-zone record behind a
          # subnet route for the corp Mac — and that asymmetry is in the mechanism, not
          # merely the spelling.
          #
          # `vip` is the service's tailnet address, pinned — the one exception to « no hardcoded
          # IPs » above, because a firewall opening needs an address and cannot follow a name.
          # The corp bare-metal reaches these two screens through its subnet router's
          # metalspace-guard (modules/nixos/baremetal-segment.nix), which accepts exactly these
          # VIPs; the activation refuses the opening when a VIP no longer matches the service's
          # DNS answer, so a re-assigned address closes the door instead of moving it.
          #
          # Where a seat's screen (tcp/5900, listening on every address: macOS's Screen Sharing is
          # a SIP-protected launchd socket with no bind) is reachable, and why:
          #   * home LAN: by design (the operator's macOS credentials guard it; the home segment is
          #     unmanaged, see home-segment-unmanaged-fabric-via-tailnet);
          #   * tailnet: through these services only, by the grants (console role, and the corp box
          #     for `reachedByOffTailnetVzHosts`);
          #   * fabric: only the corp box, only to these VIPs, through metalspace-guard's earned set.
          rdp-bioskop = {
            exposure = "internal";
            advertisers = [ "bioskop" ];
            endpoints = {
              "tcp:5900" = "tcp://localhost:5900";
            };
            ip = [ "tcp:5900" ];
            vip = "100.73.113.146";
            reachedByOffTailnetVzHosts = true;
          };
          rdp-nikopol = {
            exposure = "internal";
            advertisers = [ "nikopol" ];
            endpoints = {
              "tcp:5900" = "tcp://localhost:5900";
            };
            ip = [ "tcp:5900" ];
            vip = "100.77.231.247";
            reachedByOffTailnetVzHosts = true;
          };
          # The one REMOTE destination: the corp Mac never joins the tailnet (VPN
          # binaries are not allowed on it), so its screen needs an advertiser that can
          # reach it.  Its FABRIC address, never its LAN one — nikopol is itinerant, and
          # off-site `192.168.1.x` would designate a stranger's machine in a hotel.
          rdp-vzhost-nikopol = {
            exposure = "internal";
            advertisers = [ "nikopol-nixos" ];
            endpoints = {
              "tcp:5900" = "tcp://${baremetal.nikopol.vzHostAddress}:5900";
            };
            ip = [ "tcp:5900" ];
          };
        };
      };
      # Internet-facing anchor: Bouygues Telecom (Bbox) residential
      # connection, dynamic public IPv4 tracked by Duck DNS at
      # mammoth-skate.duckdns.org.  Port-forwards from the WAN router
      # map specific ports onto bioskop inside the LAN:
      #
      #   WAN tcp/2222   →  bioskop  tcp/22     (SSH)
      #
      # Additional ports can be added here as they are configured on the
      # router.  Consumers that need a stable internet URL (e.g.
      # off-LAN SSH, tailscale DERP relay, remote headscale join) read
      # from this block instead of hard-coding strings.
      wan = {
        ddnsHostname = "mammoth-skate.duckdns.org";
        router = "mammoth-skate";
        isp = "bouygues";
        # Port-forward map: externalPort → { hostName, internalPort, protocol, scheme }.
        # Only ports actually configured on the Bbox live here; adding
        # a new one requires both a router config change and an entry
        # here.  Every forward is public by construction (the internet reaches it), so its
        # scheme must be an encrypted one (checks.endpoint-exposure).
        portForwards = {
          "2222" = {
            hostName = "bioskop";
            internalPort = 22;
            protocol = "tcp";
            scheme = "ssh";
            description = "SSH into bioskop from off-LAN";
          };
          # Port 41841 (headscale) removed while headscale hibernates: closed on the router by hand, it comes back
          # with headscale. Port 3478 (STUN) removed: headscale now uses Tailscale's public
          # DERP map which includes public STUN servers (stun.l.google.com,
          # etc.) for NAT traversal. DERP relays also from Tailscale
          # infrastructure when direct WireGuard connections fail.
          # Self-hosted DERP/STUN disabled to avoid off-LAN reachability
          # complexity.
        };
      };
    };
}
