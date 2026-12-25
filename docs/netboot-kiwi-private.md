# Netboot Kiwi — Réseau privé (172.32.0.0/24)

> Flow complet (C4/UML) : voir [netboot-bringup.adoc](netboot-bringup.adoc).
> Chaque serveur Darwin de la fleet (`bioskop` ou `nikopol`) peut servir une cible sélectionnée.
> Kiwi est la première cible du registre extensible `flake/netboot-targets.nix`. L'ancien module NixOS
> (dnsmasq proxyDHCP + `/srv/tftp`) a été supprimé (déprécié).

## Architecture

```
┌──────────────────────────────────────────────────────────────┐
│  bioskop (Mac Mini, macOS 26.2)                              │
│                                                              │
│  en0 (10G Ethernet) ◄──── cable ────► kiwi (iMac8,1)        │
│  IP: 172.32.0.1/24                                          │
│                                                              │
│  Services sur macOS:                                         │
│  ├── BSDP+DHCP server (Python, port 67) — DHCP + BSDP       │
│  ├── tftpd (macOS, /private/tftpboot) — TFTP                │
│  └── Boot file (nixos-netboot.efi, UKI)                      │
│                                                              │
│  en9 (Thunderbolt) ──► LAN (bbox) — accès internet           │
└──────────────────────────────────────────────────────────────┘
```

## Services

### BSDP+DHCP server
- **Fichier** : `modules/darwin/netboot-server.d/bsdp-server.py` (packagé par `netboot-server.nix`)
- **Langage** : Python 3
- **Port** : UDP 67
- **Bind** : 0.0.0.0:67 (filtre MAC kiwi: 00:22:41:2d:98:66)
- **IP pool** : 172.32.0.10-20
- **State machine** : DISCOVER→OFFER (BSDP LIST), INFORM (LIST)→ACK (LIST), INFORM (SELECT)→ACK (SELECT/ACK)
- **Options envoyées** : 43 (BSDP), 54 (server-id), 60 (vendor-class), 66 (TFTP server), 67 (bootfile)

### TFTP server
- **Service** : macOS tftpd (`/usr/libexec/tftpd`)
- **Root** : `/private/tftpboot`
- **LaunchDaemon** : `/Library/LaunchDaemons/org.nixos.tftpd.plist` (géré par Nix)
- **Instance Apple** : `com.apple.tftpd` désactivée et déchargée à l'activation pour éviter deux listeners UDP 69
- **Debug** : `-d 15 -l` (paquets, opérations simples, options et accès) ; consultation avec `sudo /usr/bin/log show --last 5m --info --debug --predicate 'process == "tftpd"'`

### Boot file (UKI EFI, voir netboot-bringup.adoc)
- `/private/tftpboot/nixos-netboot.efi` — UKI unique (noyau + initrd + cmdline), x86_64 EFI
- Produit par `nixosConfigurations.kiwi-netrescue` ou `kiwi-netinstall` selon la variante
  (`modules/nixos/nerd-netboot.nix` + `hosts/kiwi/netboot.nix`) et synchronisé
  depuis le store Nix à l'activation (`netboot-server.nix`, option `ukiImage`). Plus de `pxelinux.0` (BIOS).

### Réseau
- **en0** : 172.32.0.1/24 (statique)
- **Subnet** : 172.32.0.0/24 (hors des ranges alloués: 192.168.x, 10.x, 172.16-31.x)
- **Firewall** : actif (exception Python ajoutée)

## Provisioning Nix

### Module darwin (`services.netbootServer`, déjà créé)
- `modules/darwin/netboot-server.nix` — BSDP server + tftpd + en0 config
- Service launchd pour le BSDP server
- Activation de tftpd
- Configuration réseau en0 (IP statique)
- Boot file : UKI (dérivation Nix) synchronisé dans `/private/tftpboot`

### Points d'attention
- Le script Python doit être packagé en dérivation Nix
- Les boot files (initrd 516MB) sont volumineux — considérer un fetch depuis un cache
- Le firewall macOS doit avoir une exception pour le binaire Python
- Le subnet 172.32.0.0/24 doit être documenté dans le catalog netplan

## Validation
- kiwi got lease 172.32.0.10/24, ping OK (0% loss, ~0.5ms)
- ens5 UP, link detected (1000baseT full-duplex)
- BSDP server reçoit les DISCOVER et répond avec OFFER + BSDP LIST
- TFTP non encore testé (netboot complet pas encore lancé)

## Prochain test
- Boot kiwi en mode netboot (touche N) sur le réseau privé
- Vérifier le state machine BSDP complet (LIST → SELECT → ACK)
- Vérifier le TFTP download de nixos-netboot.efi

## Vérification matériel iMac 27" (nouveau)

### Mémoire (RAM)
- Vérifier la taille et la configuration : `sysctl hw.memsize`, `system_profiler SPMemoryDataType`
- Test de mémoire : redémarrer en maintenant D pour Apple Diagnostics
- Vérifier les erreurs : `sudo dmesg | grep -i "memory\|ecc\|error"`

### Disque
- Vérifier le disque interne : `diskutil list`, `diskutil info disk0`
- Vérifier la santé SMART : `smartctl -a /dev/disk0` ou `diskutil verifyDisk disk0`
- Vérifier l'espace disponible : `df -h /`

### Réseau (pour netboot)
- Vérifier les interfaces : `networksetup -listallhardwareports`, `ifconfig -a | grep -E '^[a-z]|inet '`
- Vérifier la connectivité : `ping -c 3 192.168.1.254` (bbox), `ping -c 3 192.168.1.129` (bioskop)
- Vérifier l'adresse MAC : `ifconfig en0 | grep ether`

### Netboot sur le nouveau iMac
1. Configurer l'interface dédiée (Ethernet) avec une IP statique
2. Activer le serveur BSDP (module darwin netboot-server)
3. Boot files : synchronisés par l'activation darwin
4. Booter l'iMac (touche N)
5. Vérifier les logs BSDP et TFTP

### Provisioning Nix pour nikopol
Le module `modules/darwin/netboot-server.nix` est paramétrable :
- `serverIp` : IP du serveur sur le réseau privé
- `subnetPrefix` : préfixe du subnet (ex: "172.32.0")
- `clientMac` : MAC de la cible sélectionnée (`kiwiMac` reste un alias de compatibilité)
- `bootfile` : fichier de boot (nixos-netboot.efi par défaut, EFI uniquement)
- `tftpRoot` : répertoire TFTP
- `ipPoolStart` / `ipPoolEnd` : pool DHCP
- `serverName` : nom du serveur

Les variantes de nikopol sont générées automatiquement, sans instance manuelle du module :

```sh
ndh-switch --netrescue --netboot-target kiwi nikopol <sha-complet-pousse-et-merge>
ndh-switch --netinstall --netboot-target kiwi nikopol <sha-complet-pousse-et-merge>
```

Le serveur revient au mode normal avec `ndh-switch nikopol <sha-complet-pousse-et-merge>`.
Un seul serveur doit être actif sur un lien physique netboot donné.
Pour l'iMac 27", vérifier d'abord la mémoire et le disque (voir section ci-dessus).