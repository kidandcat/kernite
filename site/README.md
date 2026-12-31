# Kernite Static Landing Page (`site/`)

Self-contained static HTML/CSS/JS landing page for Kernite (`v0.13.0`, MIT License). Zero external CDN calls, zero tracking scripts, zero build step required. All three OFL webfonts are self-hosted in `site/fonts/`.

## Deploy with Caddy (1 minute)

1. Copy `site/` to your server (for example `/srv/kernite/site/`):
   ```sh
   rsync -av --delete site/ user@server:/srv/kernite/site/
   ```
2. Copy [`Caddyfile.example`](Caddyfile.example) into your Caddy configuration, replace `kernite.example.com` with your domain, and point DNS (`A`/`AAAA`) at the server.
3. Reload Caddy:
   ```sh
   sudo systemctl reload caddy
   ```

## Deploy with GitHub Pages (1 minute)

`site/.nojekyll` is already included. Add `.github/workflows/pages.yml` using `actions/upload-pages-artifact@v3` with `path: site` and `actions/deploy-pages@v4`, then set **Settings → Pages → Source** to **GitHub Actions**.

## Local preview

```sh
python3 -m http.server 8080 --bind 127.0.0.1 --directory site
```

Open `http://127.0.0.1:8080/` in a browser. Every path is relative (`./`), so the page works identically at a domain root or under a subpath (such as `/kernite/` on GitHub Pages).

## Contents

- `index.html` — Semantic HTML5 document (English)
- `styles.css` — Self-contained monograph stylesheet (fluid type, container-query table, themed browser surfaces)
- `copy.js` — Progressive enhancement for code copy buttons (Invoker Commands + click fallback)
- `fonts/` — Self-hosted Archivo, Public Sans, and Commit Mono `.woff2` files (~83 KB total) + `OFL-LICENSES.txt`
- `favicon.svg` — Geometric mineral-cleavage monogram
- `og-card.png` — 1200×630 Open Graph preview image
- `.nojekyll` — Disables Jekyll processing on GitHub Pages
- `Caddyfile.example` — Ready-to-use Caddy config with strict CSP and cache headers
