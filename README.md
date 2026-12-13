# WWS Release-Spiegel

Signierte Release-Pakete von WWS für Self-Hosting. Gleicher Inhalt wie `https://releases.kassier.eu`, nur die gehaltenen
Versionen, ohne Verlauf. Kein Quellcode.

Installation: `curl -fsSL https://releases.kassier.eu/install.sh | sudo bash` (fällt auf diesen Spiegel zurück).
Prüfung: `index.json` und `SHA256SUMS` sind mit dem Release-Schlüssel signiert, dieser mit dem Wurzelschlüssel aus
`install.sh`.
