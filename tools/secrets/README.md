# Secrets

IBKR paper trading credentials, encrypted at rest with [sops](https://github.com/getsops/sops) + [age](https://github.com/FiloSottile/age).

## ⚠ Demo key rotation required before real use

The `.sops.yaml` at the repo root currently lists ONE age recipient:

```
age1xg3xfw5l6x99yga8exmuxg9k9lrpzjkmkz2nt88v6fkdgzmusggsc63lww
```

This key was generated in an ephemeral Claude Code sandbox. The corresponding **private key** lives at `tools/secrets/age-key.txt` and was committed to git **only by accident** if at all — it should be in `.gitignore` and treated as compromised regardless.

**Before you put real IBKR credentials anywhere near this repo:**

1. Generate your own age key on your own machine (see below)
2. Replace the demo recipient in `.sops.yaml` with your public key
3. Delete `tools/secrets/age-key.txt` if it exists in your checkout
4. Re-encrypt `paper.env.enc` with your new key (see below)

The encrypted `paper.env.enc` currently in the repo contains only `CHANGEME` placeholder values, not real credentials.

## Initial setup (one-time, per developer)

### 1. Install tooling

- macOS: `brew install age sops`
- Linux: `apt install age` (sops binary from [releases](https://github.com/getsops/sops/releases))

### 2. Generate your age key

```sh
mkdir -p ~/.config/sops/age
age-keygen -o ~/.config/sops/age/keys.txt
```

This writes the private key to `~/.config/sops/age/keys.txt` (sops's default search path) and prints the public key. Save the public key — you'll add it to `.sops.yaml`.

### 3. Add your public key to .sops.yaml

Edit `.sops.yaml` at the repo root and add your `age1...` public key to the recipients list. To **add** yourself without breaking other recipients:

```yaml
creation_rules:
  - path_regex: tools/secrets/.*\.env$
    age: >-
      age1xxxxx_existing_recipient,
      age1yyyyy_your_new_key
```

### 4. Rotate the encrypted files to include the new key

```sh
sops updatekeys tools/secrets/paper.env.enc
```

This re-wraps the data key under the updated recipient set without changing the plaintext.

### 5. (Demo key rotation only) regenerate ciphertext from scratch

If you're rotating away from the demo key:

```sh
# Decrypt with the demo key (still listed as a recipient)
SOPS_AGE_KEY_FILE=tools/secrets/age-key.txt \
  sops --decrypt --input-type dotenv --output-type dotenv \
  tools/secrets/paper.env.enc > tools/secrets/paper.env

# Edit tools/secrets/paper.env, fill in real credentials

# Remove the demo recipient from .sops.yaml first, then:
./tools/secrets/encrypt.sh

# Delete the compromised demo key
rm tools/secrets/age-key.txt
```

## Daily use

### Decrypt to environment variables

```sh
eval "$(./tools/secrets/decrypt.sh)"
echo "$TWS_USERID"  # should print your paper username
```

### Edit credentials

```sh
sops tools/secrets/paper.env.enc
```

sops opens the file in `$EDITOR` with decrypted content; on save it re-encrypts in place.

### Or edit the plaintext template and re-encrypt

```sh
cp tools/secrets/paper.env.example tools/secrets/paper.env
# edit tools/secrets/paper.env
./tools/secrets/encrypt.sh   # encrypts and shreds the plaintext
```

## Adding a new developer

1. They generate their own age key (`age-keygen -o ~/.config/sops/age/keys.txt`)
2. They share the **public** key (starts with `age1...`) over a trusted channel
3. An existing recipient adds it to `.sops.yaml` and runs:
   ```sh
   sops updatekeys tools/secrets/paper.env.enc
   ```
4. Commit the updated `.sops.yaml` and `paper.env.enc`

## Rules

- Never commit the plaintext `paper.env` — gitignored, encrypt and remove instead
- Never commit any age private key (`*.key`, `age-key.txt`, `keys.txt`) — gitignored
- Never paste credentials into chat, including Claude Code, PR descriptions, or commit messages
- Rotate the IBKR paper password if you suspect compromise; re-encrypt immediately
- The `paper.env.example` template is committed and contains only placeholders — keep it that way
