# Action123 MCP Server (`Action123MCP`)

**Action123MCP** is a native Swift **Model Context Protocol (MCP)** server (`stdio` JSON-RPC 2.0) that lets AI agents inspect websites or dashboards, handle login via **macOS Keychain secrets** or **persisted browser sessions**, generate timed demo storyboards, and render **4K 60fps Action123 MP4 demo videos**.

[Project page and demo](https://portfolio.neftalirj.com/projects/action123) · [Back to the main README](README.md)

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

Release binary, relative to the repository root:
```text
.build/release/Action123MCP
```

---

## Add to `mcp.json` (Antigravity / Claude / Cursor)

Use the absolute path of your own clone in `command`.

```json
{
  "mcpServers": {
    "action123": {
      "command": "/absolute/path/to/action123/.build/release/Action123MCP",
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

Replace the example URLs with your own.

### 1. Landing page demo (4K 60fps)
> *"Use `action123` to inspect `https://example.com`, write a script that explains its main benefits, and export a 4K 60fps demo video (`16:9`, `Midnight Aurora` background)."*

### 2. Dashboard behind a login (Keychain secrets)
1. Store the credentials in Keychain with `manage_demo_secrets`. Listing secrets returns only their names, never their values.
   > *"Use `manage_demo_secrets` to store my email as `DASHBOARD_EMAIL` and my password as `DASHBOARD_PASSWORD`."*

   Anything you type in the chat is visible to the AI client. Use a demo account instead of a personal or production password.
2. Generate the demo:
   > *"Use `action123` to open `https://app.example.com/dashboard`, signing in at `https://app.example.com/login` with the secrets `DASHBOARD_EMAIL` and `DASHBOARD_PASSWORD`. Walk through the main metrics and tabs, then export a 4K 60fps demo video."*

### 3. Dashboard with a saved session
> *"Use `action123` to record a demo of `https://app.example.com/dashboard`, reusing the signed-in session. Generate a `dashboard_walkthrough` storyboard and export a 4K 60fps MP4."*

### 4. 4K cover image (`generate_demo_cover`)
> *"Use `action123` (`generate_demo_cover`) to create a 4K PNG cover of `https://example.com` showing the home page on a `Midnight Aurora` background (`16:9`, `padding: 56`, `corner_radius: 20`)."*

---

## Quick 1-Command Terminal Test

Run this from the repository root after building:

```bash
printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"generate_demo_video","arguments":{"url":"https://apple.com","demo_style":"landing_tour","duration_seconds":10,"resolution":"4k","output_path":"'"$HOME"'/Desktop/my-first-demo.mp4","style":{"background":"Midnight Aurora","aspect_ratio":"16:9"}}}}' \
| ./.build/release/Action123MCP
```
