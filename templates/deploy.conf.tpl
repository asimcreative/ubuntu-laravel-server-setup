# Deploy settings for {{DOMAIN}}, read by laravel-deploy.
# Same format as setup.conf: KEY=value, parsed (never executed).

# Git repository and branch (or tag). For a private repository, give the
# deploy user a key: ssh-keygen -t ed25519, then add ~/.ssh/id_ed25519.pub to
# the repository's deploy keys.
REPO="{{REPO}}"
BRANCH="{{BRANCH}}"

PHP_VERSION="{{PHP_VERSION}}"

# Releases kept in releases/ (the current one is never removed). At least 2
# so that `laravel-deploy --rollback` has somewhere to go.
KEEP_RELEASES="5"

# Run `php artisan migrate --force` before switching (or pass --migrate).
RUN_MIGRATIONS="no"

# Front-end build: auto (when package.json exists), yes (required) or no.
BUILD_ASSETS="auto"
# Delete node_modules after the build to save disk space (keep it for SSR).
KEEP_NODE_MODULES="no"

# Optional URL checked after the switch, e.g. https://{{DOMAIN}}/up
# A failing check rolls back to the previous release automatically.
HEALTH_URL=""
