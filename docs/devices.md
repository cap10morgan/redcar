# Devices

A Mac running Redcar can let your iPhone, iPad and other Macs see its agents and steer them. This
page explains how that works, what it protects you from and what it doesn't.

Whoever can connect can start agents, and agents run commands on that Mac. Treat a paired device
like a key to the Mac.

## Using it

**On the Mac**, open Devices and turn on "Let my other devices connect". It is off until you do.
Then let it take a new device, and keep it open while you pair.

**On the other device**, open Devices and pick the Mac. Both screens show a six-digit number. If the
numbers are the same, say so **on both**. If they differ, or if a number appears that you didn't ask
for, say no.

The Mac stops taking new devices after it has paired one, or after five numbers were shown without
success.

To take access away, remove the device in the Mac's Devices list. Its connection ends at once, what
it asked for and is still being prepared is cancelled, and it can't come back without pairing again.
Agents it started before are ordinary agents and keep going; stop them yourself if you want to.
Triggers it added or changed stay too, so look through Triggers after removing a device you no longer
trust.

A device can have the Mac clone a repository from GitHub, by starting an agent there or by saying that
one should work there. The Mac uses its own GitHub account for that.

A device can't turn on a trigger that runs a script, change the script of one that is on, or change a
project's setup script. Those run with nobody asked, so they take someone at the Mac.

## Away from home, with Tailscale

Redcar has no server of its own and never sends anything through one. On the same network, devices
find the Mac by themselves. From elsewhere they need a way to reach it, and
[Tailscale](https://tailscale.com) is an easy one:

1. Install Tailscale on both and sign in to the same tailnet.
2. If you pair at home, there is nothing else to do. The Mac tells its paired devices its Tailscale
   name and address whenever they connect, and they try those too.
3. To pair from elsewhere, type one of the names or addresses the Mac lists under Devices, such as
   `studio.example.ts.net` or `100.64.0.1`.

Any other VPN works the same way as long as the Mac has an IPv4 address the device can reach.

If your tailnet has access rules, they have to allow the two ports below. Don't forward these ports
on your router: Redcar is built to withstand strangers, but there is no reason to invite them.

## Ports

| Port | What for | When it is open |
| --- | --- | --- |
| TCP 47470 | Paired devices | While "Let my other devices connect" is on |
| TCP 47471 | Pairing | Only while the Mac is taking a new device |

If another program, or another person's Redcar on the same Mac, already uses one of them, Redcar
takes a free port instead. Devices on the same network find it by themselves. When you type an
address for pairing, add the port the Mac shows, such as `studio.example.ts.net:50123`.

Both listen on IPv4 only. If macOS asks whether Redcar may accept incoming connections, allow it.

## When it doesn't connect

- **"Redcar isn't allowed to use your local network"** or **"Redcar can't be found by other devices
  yet"**: turn on Local Network for Redcar in the system's Privacy & Security settings. Redcar keeps
  trying and notices within a few seconds. Until then, connecting by address still works.
- **"Redcar couldn't get this device's key from the Keychain"**: macOS asked whether Redcar may use
  its key, and the answer was no. Choose Try Again and allow it. Redcar doesn't ask again by itself.
- **"no longer allows this device"**: it was removed on the Mac. Pair again.
- **"Couldn't find …"**: the Mac is asleep, Redcar isn't open on it, or the two are on different
  networks. A sleeping Mac can't be reached, and Redcar doesn't keep a Mac awake.
- **"Update Redcar …"**: the two versions can't talk to each other. The message says which side is
  older, on the device and on the Mac's Devices screen.
- Some guest and office networks keep devices apart. Use Tailscale there.

An iPhone or iPad is connected only while Redcar is open. It reconnects when you come back.

## How it works

### Keys instead of passwords

Each device makes one P-256 key pair and keeps the private key in its Keychain, never in iCloud.
Pairing gives each side the other's public key. No password or shared secret exists, so none can leak.

On an iPhone or iPad, and in a Mac app signed by a developer team, the key stays on that device: it
can't be used from a backup restored onto another one.

**A Mac app built without a developer team, as the README describes, is different.** It can only use
the Mac's login Keychain. That is a file: it is part of the Mac's backups, still locked with your login
password, and moves to a new Mac with your account. The key then works on both Macs. If a backup gets
into the wrong hands, or you give the old Mac away without erasing it, delete "Redcar device key" in
Keychain Access and open Redcar again. Then remove this Mac from your other devices and pair them anew.
macOS may also ask for permission again after each new build.

Every connection uses TLS 1.3, and both sides have to prove that they hold their key. Redcar accepts
exactly the keys it was paired with. Certificate authorities, names and addresses play no part: they
only help to find a Mac, never to trust it. Older TLS versions and resumed sessions are refused, the
latter because they could outlast a removal.

The list of paired devices is a plain file, `devices.json`, in Redcar's folder in Application
Support. It holds names, addresses, dates and fingerprints of public keys. If it is damaged, Redcar
sets it aside and trusts nobody until you pair again.

### Pairing

Before pairing the two sides can't know each other's keys, so someone on the network could sit in
between and pretend to be each to the other. The six digits are there to catch that. They are
computed from both keys, a random number from each side and both names. Someone in the middle has to
use keys of their own, which changes the digits.

The Mac also commits to its random number before it sees the other one, so nobody can try numbers
until the digits happen to match. An attacker gets one blind guess in a million each time a number
is shown, at most five times before pairing turns itself off. And it still takes a person on each
side to say yes.

### Connections

- The Mac tells a device that it is welcome only after it has checked its key. Until then the device
  doesn't count itself as connected.
- Each command that changes something has its own id. If the connection breaks before the answer
  arrives, the device asks again with the same id, and the Mac answers without doing it twice.
- If the connection doesn't come back within a few seconds, the command fails and says whether it
  may have gone through.
- A device that can't keep up gets the current state once it has caught up, not everything it missed.
- Long conversations arrive in parts, the newest first. Answers and news go in between, and a part that
  has arrived isn't sent again.
- Devices can't change a Mac's settings, including whether devices may connect, and can't sign it in
  to or out of Jira. Only the Mac itself can.
- What a device does is done under the name it was paired with.

## What it protects against

- **Someone on your network, or on the way, listening or changing things.** Everything is encrypted
  and checked. Recordings stay unreadable even if a key is stolen later.
- **Someone pretending to be your Mac or your device.** They don't have the key.
- **Unpaired devices.** They are turned away before Redcar reads anything from them. Outside pairing,
  no part of Redcar talks to them.
- **Someone in the middle while you pair**, if you really compare the numbers.
- **Strangers opening lots of connections.** There are limits on how many, how long and how much, and
  the oldest unproven one is dropped first. Someone determined on your network can still make Redcar
  slow to reach. They can't get in that way.

## What it doesn't protect against

- **A paired device in the wrong hands.** Whoever can unlock your phone and open Redcar can steer
  your agents. Remove a lost device on the Mac.
- **Saying yes without comparing the numbers.**
- **Someone who already controls your account on either device.** They can read the files and use the
  key.
- **Being seen.** On your local network the Mac announces its name and an identifier made from its
  public key, so that paired devices recognise it. Others on the network can see both, and could
  recognise the Mac on another network. To avoid that, turn off "Let my other devices connect" there.
- **What agents do.** The link decides who may give orders, not whether an order is wise.
