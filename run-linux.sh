#!/bin/sh
# Lance l'appli sur le PC (démarre Ollama au besoin).
cd "$(dirname "$0")"
curl -s -m2 localhost:11434 >/dev/null || { ollama serve >/tmp/prof-maison-ollama.log 2>&1 & sleep 3; }
ollama list | grep -q gemma3:4b || ollama pull gemma3:4b
exec flutter run -d linux --release
