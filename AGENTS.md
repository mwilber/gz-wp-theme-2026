# Repository Guidelines

## Project Structure & Module Organization
This repository is the “GreenZeta 2026” custom WordPress theme folder located under `wp-content/themes/greenzetatwentysix`. Theme files live at the repo root. Current templates include `front-page.php`, `home.php`, `index.php`, `page.php`, `single.php`, `archive.php`, `search.php`, and `404.php`, with `functions.php` for setup. Deployment-marker helpers live in `inc/`. Reusable pieces live in `template-parts/` (for example: `hero.php`, `card.php`, `content-page.php`, `content-single.php`, `content-none.php`), and static assets should go under `assets/` (for example: `assets/css/`, `assets/js/`, `assets/images/`). Update this guide as the structure evolves.

## Build, Test, and Development Commands
- `php -l functions.php` — check theme PHP syntax using the PHP CLI.
- No build or automated test suite is configured.

## Coding Style & Naming Conventions
`.editorconfig` defines UTF-8, LF endings, and two-space indentation for PHP, matching the existing theme. Use `php -l` to check changed PHP files. If you introduce JS/CSS tooling, document its configuration. Use WordPress-friendly naming and file patterns. Example: `template-parts/header-site.php` for template parts, and `assets/css/theme.css` for compiled styles.
When making front-end changes, also update the block editor experience as needed (editor styles, layout, and content widths) so the editing UX stays aligned with the front end.

## Testing Guidelines
There are no tests or testing frameworks configured yet. If tests are added, document the framework (e.g., PHPUnit, Jest), naming conventions (e.g., `*Test.php`), and any coverage expectations.

## Design & Layout Requirements
The visual target is the `design.png` mockup. Content should come from WordPress admin fields; do not hardcode card content. Layout must be responsive from portrait mobile to widescreen desktop. The main content container should not exceed 1200px width, while background and navigation span the full browser width. The official GreenZeta green used in the top nav is `#7bb951`. No styling has been applied yet; keep future styles aligned with the mockup’s card-based layout.

## Current Implementation Notes
- Styles live in `style.css` and are enqueued in `functions.php` via `greenzeta_2026_enqueue_assets()`, alongside the Roboto Google Font and `assets/js/navigation.js`.
- Menus: `primary` renders as a hamburger toggle in `header.php`; `social` renders as icon badges in the hero and in `footer.php` (URL host mapping drives the icon).
- Social links open in a new tab and set `aria-label` and `title` attributes from menu item titles.
- Hero content is editable via a Front Page meta box (headline, subhead, comma-separated skills) stored on the page.
- Header height is capped at 40px, logo is centered, and custom logo images are constrained in height.
- Comments are disabled site-wide via theme hooks in `functions.php`, and comment templates are omitted from `single.php`.
- Featured images are used in cards with the `greenzeta-card` size.
- Theme settings live in `theme.json` (content size is 1200px).
- The README includes current admin setup steps for content population.
- Projects are now a CPT with `archive-project.php` and `single-project.php`, linked to Posts/Updates via `project_id` meta; legacy `project` taxonomy was removed.
- Project cards use `tag_line` (fallback: "Development Project") as the card title and show the project title as the label; project content cards show tag pills from post tags.
- Potential migrations from production (see `functions-production-reference.php`, remove before shipping): slug-based body class, ACF global options page, custom taxonomy ordering, and a `pre_get_posts` hook to include CPTs in category/tag archives if needed.
- Seasonal palettes are driven by CSS variables in `assets/css/cityscape.css`; a date-based selector runs on load, and `window.setSeasonPalette('summer'|'autumn'|'winter'|'spring')` is available in the console for quick testing.
- Breadcrumbs are rendered via `greenzeta_2026_render_breadcrumbs()` on singles, pages, and archive listings.
- Updates admin list supports Project column, quick edit, and bulk edit for `project_id`.
- Custom meta for Posts, Updates, Portfolio, and Projects is exposed under REST `meta` by the existing `init` registrations in `functions.php`, with Editor write authorization (`edit_posts`). The README lists keys, types, storage formats, and verification steps. Page hero fields remain outside this scope.
- GA4 tracking is hard-coded in `header.php` using measurement ID `G-SXNPT397RN`.

## QA Checklist
- Verify layout at 360, 768, 1024, 1200, and 1440+ widths.
- Confirm the main content stays at 1200px max width while header/footer backgrounds remain full width.
- Ensure card grids wrap cleanly and featured images render with the `greenzeta-card` size.
- Check keyboard navigation (skip link, menu items, card links) for visible focus states.

## Commit & Pull Request Guidelines
Use commit messages in this format: one sentence describing the change, followed by a concise bullet list of high-level changes. Example:
`Add theme scaffold and guidelines`
`- add core templates`
`- document contributor rules`
For pull requests, include:
- A short description of the change and its intent.
- Links to related issues or tickets (if any).
- Screenshots or recordings for UI changes.

## Configuration & Environment Notes
This theme lives under `app/public/wp-content/themes/greenzetatwentysix`. If local setup requires specific WordPress versions, plugins, or environment variables, document them here. When adding theme setup, note any required features (e.g., custom post types, theme supports) and where they are registered (typically `functions.php`). The display name “GreenZeta 2026” should be set in `style.css` under the `Theme Name` header.

GitHub Actions deployment lives in `.github/workflows/deploy-dev.yml`. Pushes to `master` and single-level `feature/*` branches automatically deploy to dev.greenzeta.com. Nested feature branches, other branches, tags, forks, and branch deletions do not deploy; manual runs are unavailable. Both `github.actor` and `github.triggering_actor` must be `mwilber` or `cursor[bot]`. Trusted repository write access is the primary boundary; the actor check is an additional guard that workflow writers could change. The `greenzeta-dev` environment must allow branch rules `master` and `feature/*`, without tag rules, reviewer gates, or wait timers. It holds secret `GREENZETA_DEV_DEPLOY_SSH_KEY` and variables `GREENZETA_DEV_SSH_HOST`, `GREENZETA_DEV_SSH_USER`, and `GREENZETA_DEV_KNOWN_HOSTS`. The pinned checkout action and `git archive` package the triggering commit; `.gitattributes` excludes docs, CI, scripts, and development metadata. SSH uses a server-side forced command (`~/bin/gz-theme-receive`) to install the theme and retain five previous releases. A newer push cancels an in-progress deployment; the receiver waits for the lock and restores the old theme if interrupted during the swap. Deleting a feature branch does not redeploy; the next push to `master` restores master on dev. Repository-level Actions secrets remain empty.

Production releases run only from Matt's Mac using `scripts/release-prod.sh <tag>`, with the local `gz-prod` SSH host (or `GZ_PROD_SSH_HOST` override). The script validates release tags (letters, digits, dots, dashes and underscores; starts with a letter or digit; no consecutive dots; maximum 200 characters), verifies tag ancestry on `origin/master`, and requires tag confirmation. Both `scripts/release-prod.sh` (executable) and `scripts/server/gz-theme-receive` are tracked in Git and excluded from deployed theme packages by `.gitattributes`. Install the server script outside the web root with `SITE_DIR` set for each server. Do not create production secrets, environments, or workflows in GitHub. See the README for release steps.

The November 2026 probe deployments prompted the deployment hardening; the replacement limits GitHub deployment to dev.

Content promotion uses the executable, tracked `scripts/promote-dev-to-prod.sh`, run manually from Matt's Mac. `--dry-run` previews changes. Keep its setup instructions from the promotion ZIP for new checkouts; content promotion has no CI integration, and the script is excluded from deployed theme packages by `.gitattributes`.

`functions.php` loads `inc/deployed-marker.php`, which displays a page-head HTML comment and an administrator-only admin-bar item for master/feature branch markers. The receiver writes `deployed.txt` with the branch/tag and commit, replacing any packaged marker; never commit this generated file. Release-tag markers display nothing. Install the tracked receiver reference separately on dev to enable markers, retaining its existing `SITE_DIR` and forced-command SSH restriction. Updating the production receiver is optional and requires preserving its production `SITE_DIR`.
