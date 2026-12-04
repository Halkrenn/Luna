---
name: luna-release
description: >-
  Packages, tags, pushes, and verifies a Luna WoW addon release for GitHub and CurseForge.
  Use when the user asks to push accumulated fixes, cut a release, or build a CurseForge zip.
---

# Luna Release & CurseForge Packaging

## Steps

1. **Pre-release checks**
   - Verify every `.lua` file in the root and `Data/` matches `Luna.toc` (and no unlisted `.lua` files exist on disk).
   - Verify `git status` has no unintended files and `LICENSE` is GNU GPL v3.

2. **Bump version & changelog**
   - Update `Luna.VERSION` in `Core.lua`.
   - Update `## Version:` in `Luna.toc`.
   - Prepend a `## <version>` section to `CHANGELOG.md` (heading must match `<version>` exactly; `.github/workflows/release.yml` extracts only that section for the GitHub Release body).

3. **Commit, tag, and push**
   - Stage only the release files (keep `dist/` untracked/gitignored).
   - Commit with a concise summary ending in `(<version>)`.
   - Create an annotated tag: `git tag -a v<version> -m "Luna <version>"`.
   - Push both branch and tag: `git push origin main v<version>`.

4. **Build & verify CurseForge zip (`dist/Luna-<version>.zip`)**
   - Create `dist/Luna-<version>.zip` (`ZIP_DEFLATED`) with top-level folder `Luna/` containing:
     - `Luna/Luna.toc`
     - `Luna/LICENSE`
     - `Luna/*.lua`
     - `Luna/Data/*.lua`
     - `Luna/Media/*.tga`
   - Run `zipfile.ZipFile(...).testzip()` (must return `None`) and list entries to verify `Luna.toc`, `LICENSE`, and all `Data/*.lua` files are present without `.git`, `docs`, `tools`, or `Media/LunaLogo.png`.

5. **Deliver to user**
   - Link the generated zip and `dist/` folder.
   - Provide CurseForge release notes as a plain bulleted list (no markdown bolding, backticks, or brackets).
