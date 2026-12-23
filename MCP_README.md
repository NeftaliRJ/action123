# Action123 MCP Server (`Action123MCP`)

**Action123MCP** is a native Swift **Model Context Protocol (MCP)** server (`stdio` JSON-RPC 2.0) that lets AI agents inspect websites or dashboards, handle login via **macOS Keychain secrets** or **persisted browser sessions**, generate timed demo storyboards, and render **4K 60fps Action123 MP4 demo videos**.

---

## Available Tools

| Tool | Purpose |
| :--- | :--- |
| `manage_demo_secrets` | Store, list (keys only, never values), or delete login credentials in **macOS Keychain** (`com.action123.mcp.secrets`). |
| `configure_output_directory` | Get or set the base output directory (`ACTION123_OUTPUT_DIR` / `~/.config/action123-mcp/config.json`). Every demo or cover automatically creates a `<base_dir>/<project-slug>/` subfolder. |
| `inspect_web_target` | Inspect a single page in WebKit (`WKWebView`), reporting headings, navigation, widgets, CTAs, `overlays`, and `visibilityState`. |
| `explore_web_app` | **Step 1:** Crawl up to 8 same-domain pages and safely probe menus, tabs, accordions, modals, carousels, filters, search, forms (never submits), and tooltips, returning ranked interactions with `result_selector` and `interest_score`. |
| `generate_demo_storyboard` | **Steps 2–3:** Build a validated `product_story` (default, 30–45s, 8–12 steps) or `landing_tour`/`dashboard_walkthrough` storyboard. |
| `generate_demo_video` | **Steps 4–5:** Render a quick `1080p` preview or final **4K 60fps MP4** with 60fps virtual clock animations, real CSS `:hover`, progressive typing, `focusSelector` framing, captions (`<= 6` words), intro/outro cards, motion blur, and page transitions. |
| `generate_demo_cover` | Capture the Home/Hero (or any scrolled section) and render a **4K PNG video cover/thumbnail** framed over an Action123 gradient/wallpaper with rounded corners and shadow. |
| `record_screen_demo` | Record a native macOS display for `duration_seconds` with cursor tracking + auto-zoom and export to 4K 60fps MP4. |

---

## Built-in MCP Prompts (`prompts/list` & `prompts/get`)

`Action123MCP` exposes ready-to-use MCP prompt templates so any compatible client can trigger workflows directly:

| Prompt | Arguments | Use Case |
| :--- | :--- | :--- |
| `create-product-demo` | `url`, `product_description?`, `demo_style?` | Inspect a landing page or web app, generate a storyboard, and render a 4K 60fps MP4. |
| `create-dashboard-demo-with-login` | `url`, `login_url?`, `username_secret`, `password_secret` | Authenticate using macOS Keychain secrets, explore dashboard widgets/tabs, and export 4K 60fps MP4. |
| `inspect-and-storyboard` | `url`, `duration_seconds?` | Research a site and return a reviewable demo script before rendering video. |

---

## Build

```bash
swift build -c release --product Action123MCP
```

Release binary:
```text
/Users/neftali/Documents/projects/personal/action123/.build/release/Action123MCP
```

---

## Add to `mcp.json` (Antigravity / Claude / Cursor)

```json
{
  "mcpServers": {
    "action123": {
      "command": "/Users/neftali/Documents/projects/personal/action123/.build/release/Action123MCP",
      "args": [],
      "env": {
        "ACTION123_OUTPUT_DIR": "~/Movies/Action123"
      }
    }
  }
}
```

> **Per-Project Folders:** By default (unless `output_path` is passed explicitly), `Action123MCP` automatically creates `<ACTION123_OUTPUT_DIR>/<project_name-or-host>/` and saves `demo-<timestamp>.mp4` and `cover-<timestamp>.png` inside that project's folder. You can also change the base folder anytime with `configure_output_directory`.

---

## Synchronized Motion & Zoom (`motion` parameter)

`generate_demo_video` executes selector steps (`hover`, `click`, `type_text`, `type_secret`) in 6 synchronized phases: **Move** (`cursor_move_duration: 0.8s`, zoom `1.0`) → **Pause** (`zoom_delay: 0.15s`) → **Zoom In** (`zoom_in_duration: 0.7s`) → **Action** (executes after zoom-in completes) → **Hold** (`min_hold: 0.8s`) → **Zoom Out** (`zoom_out_duration: 0.6s`, back to `1.0` before next move).

You can override defaults globally via `motion` or per-step in `storyboard` (`cursorMoveDuration`, `zoomDelay`, `zoomInDuration`, `zoomOutDuration`, `hold`, `zoomScale`). Missing selectors emit `warnings` without zooming, and consecutive steps on the same selector keep zoom open without pulsing.

---

## Hiding Popups, Cookie Banners & Modals (`hide_selectors`)

- `inspect_web_target` reports visible popups/modals/banners in `overlays` along with their CSS `selector`.
- Pass `hide_selectors: [".cookie-banner", "#promoModal"]` to `inspect_web_target`, `generate_demo_storyboard`, `generate_demo_video`, or `generate_demo_cover` to inject `display: none !important` on every loaded page (automatically hiding `.modal-backdrop` and restoring `body.modal-open` scrolling for Bootstrap modals).
- Scrolling uses double `requestAnimationFrame` synchronization, real `window.scrollY` tracking, smooth ~0.5s pre-scroll for off-center elements (skipping `fixed`/`sticky`), and full visible `<img>` + `background-image` loading after navigation.

---

## Ready-to-Use Prompts

### 1. Landing Page Demo (4K 60fps)
> *"Usa `action123` para inspeccionar `https://mi-producto.com`, genera el guion explicando sus beneficios principales y exporta un video demo en 4K 60fps (`16:9`, fondo `Midnight Aurora`)."*

### 2. Dashboard con Login usando Secrets (Keychain)
1. Primero guarda las credenciales en Keychain (el modelo nunca ve ni imprime los valores):
   > *"Guarda en `manage_demo_secrets` el secret `DASHBOARD_EMAIL` con mi correo y `DASHBOARD_PASSWORD` con mi contraseña."*
2. Genera el demo autenticado:
   > *"Usa `action123` para entrar a `https://app.mi-producto.com/dashboard` iniciando sesión en `https://app.mi-producto.com/login` con los secrets `DASHBOARD_EMAIL` y `DASHBOARD_PASSWORD`, recorre las métricas y pestañas principales, y genera el video demo en 4K 60fps."*

### 3. Dashboard ya Logueado (Sesión Persistente)
> *"Usa `action123` para grabar un demo de `https://app.mi-producto.com/dashboard` reutilizando la sesión ya logueada, genera el storyboard de tipo `dashboard_walkthrough` y exporta el MP4 en 4K 60fps."*

### 4. Portada / Miniatura 4K del Home (`generate_demo_cover`)
> *"Usa `action123` (`generate_demo_cover`) para generar la portada 4K en PNG de `https://mi-producto.com` mostrando el Home sobre fondo `Midnight Aurora` (`16:9`, `padding: 56`, `corner_radius: 20`)."*

---

## Quick 1-Command Terminal Test

```bash
printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"generate_demo_video","arguments":{"url":"https://apple.com","demo_style":"landing_tour","duration_seconds":10,"resolution":"4k","output_path":"'"$HOME"'/Desktop/mi-primer-demo.mp4","style":{"background":"Midnight Aurora","aspect_ratio":"16:9"}}}}' \
| /Users/neftali/Documents/projects/personal/action123/.build/release/Action123MCP
```
