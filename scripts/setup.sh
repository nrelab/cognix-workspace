#!/usr/bin/env bash
# Quick setup script for Cognix Workspace development
set -euo pipefail

# Helper to set a value in .env.local (handles macOS/Linux sed differences)
set_env_var() {
  local key="$1" value="$2"
  if [[ "$OSTYPE" == "darwin"* ]]; then
    sed -i '' "s|^${key}=.*|${key}=${value}|" .env.local
  else
    sed -i "s|^${key}=.*|${key}=${value}|" .env.local
  fi
}

echo "=== Cognix Workspace Setup ==="

# 1. Install dependencies
echo ""
echo "Installing dependencies..."
npm install

# 2. Create .env.local from template if it doesn't exist
if [ ! -f .env.local ]; then
  echo ""
  echo "Creating .env.local from .env.example..."
  cp .env.example .env.local

  # Auto-generate secrets
  AUTH_SECRET=$(openssl rand -base64 32)
  AGENT_API_KEY=$(openssl rand -base64 32)
  set_env_var "AUTH_SECRET" "$AUTH_SECRET"
  set_env_var "AGENT_API_KEY" "$AGENT_API_KEY"
  echo "  Generated AUTH_SECRET and AGENT_API_KEY"

  # --- Cognix API Key ---
  echo ""
  echo "--- Cognix API Key ---"
  echo "An API key is required to run Cognix agents."
  echo "Generate one in the Cognix app under Settings > Platform."
  echo ""
  read -rp "Paste your Cognix API key (or press Enter to skip): " COGNIX_API_KEY_INPUT
  if [ -n "$COGNIX_API_KEY_INPUT" ]; then
    set_env_var "COGNIX_API_KEY" "$COGNIX_API_KEY_INPUT"
    echo "  Set COGNIX_API_KEY in .env.local"
  else
    echo "  Skipped — set COGNIX_API_KEY in .env.local later."
  fi

  # --- Cognix Environment ID ---
  echo ""
  echo "--- Cognix Environment ID ---"
  echo "An environment defines the sandbox your agents run in."
  if command -v cognix-dev &>/dev/null; then
    echo ""
    echo "Fetching your environments via cognix-dev..."
    echo ""
    # Show a numbered list of environments
    ENV_JSON=$(cognix-dev environment list --output-format json 2>/dev/null || echo "[]")
    ENV_COUNT=$(echo "$ENV_JSON" | jq 'length')
    if [ "$ENV_COUNT" -gt 0 ]; then
      echo "$ENV_JSON" | jq -r 'to_entries[] | "  \(.key + 1)) \(.value.name) (\(.value.id))"'
      echo ""
      read -rp "Enter a number to select an environment (or press Enter to skip): " ENV_CHOICE
      if [ -n "$ENV_CHOICE" ] && [ "$ENV_CHOICE" -ge 1 ] 2>/dev/null && [ "$ENV_CHOICE" -le "$ENV_COUNT" ] 2>/dev/null; then
        SELECTED_ENV=$(echo "$ENV_JSON" | jq -r ".[$(( ENV_CHOICE - 1 ))].id")
        set_env_var "COGNIX_ENVIRONMENT_ID" "$SELECTED_ENV"
        echo "  Set COGNIX_ENVIRONMENT_ID=$SELECTED_ENV"
      else
        echo "  Skipped — set COGNIX_ENVIRONMENT_ID in .env.local later."
      fi
    else
      echo "  No environments found. Create one at https://app.cognix.khulnasoft.com or via cognix-dev."
      read -rp "Enter an environment ID manually (or press Enter to skip): " ENV_ID_INPUT
      if [ -n "$ENV_ID_INPUT" ]; then
        set_env_var "COGNIX_ENVIRONMENT_ID" "$ENV_ID_INPUT"
        echo "  Set COGNIX_ENVIRONMENT_ID=$ENV_ID_INPUT"
      else
        echo "  Skipped — set COGNIX_ENVIRONMENT_ID in .env.local later."
      fi
    fi
  else
    echo "  (cognix-dev CLI not found — install it to list environments automatically)"
    read -rp "Enter your environment ID (or press Enter to skip): " ENV_ID_INPUT
    if [ -n "$ENV_ID_INPUT" ]; then
      set_env_var "COGNIX_ENVIRONMENT_ID" "$ENV_ID_INPUT"
      echo "  Set COGNIX_ENVIRONMENT_ID=$ENV_ID_INPUT"
    else
      echo "  Skipped — set COGNIX_ENVIRONMENT_ID in .env.local later."
    fi
  fi

  # --- Agent Callback URL ---
  echo ""
  echo "--- Agent Callback URL ---"
  echo "Agents run in the cloud and need a public URL to send responses back."
  echo "For local dev, use ngrok:  ngrok http 3000"
  read -rp "Enter your callback URL (or press Enter to skip): " CALLBACK_URL_INPUT
  if [ -n "$CALLBACK_URL_INPUT" ]; then
    set_env_var "AGENT_CALLBACK_URL" "$CALLBACK_URL_INPUT"
    echo "  Set AGENT_CALLBACK_URL=$CALLBACK_URL_INPUT"
  else
    echo "  Skipped — set AGENT_CALLBACK_URL in .env.local later."
  fi
else
  echo ""
  echo ".env.local already exists, skipping env setup."
fi

# 3. Generate Prisma client and set up database
echo ""
echo "Setting up database..."
npx prisma generate
npx prisma db push

echo ""
echo "=== Setup complete! ==="

# Show reminder for any values still missing
MISSING=()
grep -q '^COGNIX_API_KEY=$' .env.local 2>/dev/null && MISSING+=("COGNIX_API_KEY")
grep -q '^COGNIX_ENVIRONMENT_ID=$' .env.local 2>/dev/null && MISSING+=("COGNIX_ENVIRONMENT_ID")
grep -q '^AGENT_CALLBACK_URL=$' .env.local 2>/dev/null && MISSING+=("AGENT_CALLBACK_URL")

if [ ${#MISSING[@]} -gt 0 ]; then
  echo ""
  echo "⚠  Still need to set in .env.local:"
  for var in "${MISSING[@]}"; do
    echo "   - $var"
  done
fi

echo ""
echo "Run 'npm run dev' to start the development server."
