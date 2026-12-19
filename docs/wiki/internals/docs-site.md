# Documentation site

The Coronet documentation site at <https://nimcoronet.github.io/coronet/> is built from the
Markdown files under `docs/` with MkDocs 1.6 and the Material theme (version pins are in
`docs/requirements.txt`). It replaced the built-in GitHub Pages Jekyll build, which could not
handle the `{{` / `{%` text that appears in some reference documents. The source tree layout under
`docs/` is unchanged, so repository comments and links to `docs/...` paths still work.

## Preview locally

From the repository root, install the pinned dependencies into a virtual environment and serve the
site with live reload:

```sh
python3 -m venv tmp/venv-docs
tmp/venv-docs/bin/pip install -r docs/requirements.txt
tmp/venv-docs/bin/mkdocs serve
```

`mkdocs serve` listens on <http://127.0.0.1:8000/> by default. To run a strict production build into
`tmp/site` (the same check CI runs):

```sh
tmp/venv-docs/bin/mkdocs build --strict -d tmp/site
```

Run both commands from the repository root so MkDocs finds `mkdocs.yml`.

## Navigation and configuration

`mkdocs.yml` at the repository root holds the site metadata, the Material theme features (light/dark
toggle, section navigation, search suggestions, code copy button), the Markdown extensions and the
explicit `nav:` tree. `wiki/Home.md` is kept as the user-guide entry point and
[index.md](../../index.md) is the landing page.

When you add or rename a page under `docs/`, add it to the matching section of `nav:` in
`mkdocs.yml`. Link to other documentation pages with relative `.md` links (for example
`[Quickstart](../getting-started/quickstart.md)`); MkDocs rewrites them to the published
URLs and `--strict` fails on links between documentation pages that do not resolve. Links to files
outside `docs/` (source files, `README.md`, `LICENSE`) must be absolute GitHub URLs such as
`https://github.com/nimcoronet/coronet/blob/main/...`, because MkDocs only serves files under
`docs_dir`. The `validation` block in `mkdocs.yml` treats links outside the site as informational
while keeping missing documentation pages as errors.

## GitHub Actions workflow

`.github/workflows/pages.yml` runs on pushes to `main` that touch `docs/**`, `mkdocs.yml` or the
workflow file, and on manual `workflow_dispatch`. Its `build` job checks out the repository, sets up
Python 3.12, runs `pip install -r docs/requirements.txt` and `mkdocs build --strict`, then uploads
the generated `site/` directory with `actions/upload-pages-artifact`. The `deploy` job publishes the
artifact to GitHub Pages with `actions/deploy-pages` using the `pages` concurrency group and the
`pages: write` / `id-token: write` permissions.

## See also

- [Contributing](../contributing.md)
- [User guide](../Home.md)
- [Home](../../index.md)
