# Stan implementacji

Prace prowadzone w Codex, 2026-11-09. Wersja rozwojowa z natywnym logowaniem QR; nie jest jeszcze kompletnym klientem Discorda.

## Obecny przepływ aplikacji

- Normalny start pokazuje logowanie QR, a nie konto demonstracyjne. Telefon z oficjalną aplikacją Discorda skanuje kod i zatwierdza sesję. Nie trzeba wklejać tokena ani przekazywać hasła aplikacji.
- Rust realizuje RSA-2048 OAEP SHA-256, nonce proof, weryfikację fingerprintu, oczekiwanie na zatwierdzenie, wymianę biletu i odszyfrowanie tokena. Wygaśnięcie, anulowanie i dodatkowa CAPTCHA mają komunikaty i możliwość ponowienia.
- Po uzyskaniu sesji aplikacja sprawdza konto przez REST i oczekuje na READY. Token zapisuje w macOS Keychain, z dostępnością WhenUnlockedThisDeviceOnly. Następny start przywraca sesję.
- Adapter Swift korzysta z Rusta: rzeczywiste serwery, kanały pobierane przy otwieraniu serwera, DM-y, stronicowana historia tekstowa i wysyłanie wiadomości z nonce. Gateway dostarcza MESSAGE_CREATE dla aktywnego kanału do UI.
- Przełączanie kanału aktywuje odbiór niezależnie od cache historii. Powrót do kanału odświeża najnowsze okno. Aktualizacje odebrane podczas ładowania nie znikają po odpowiedzi REST.
- Wylogowanie usuwa token z Keychain, anuluje oczekujące żądania i próbuje odwołać sesję przez auth/logout z limitem 5 s. Przy braku sieci gwarantowane jest usunięcie lokalne.
- Build: `./scripts/bundle-app.sh debug` buduje Rust, bindingi i lokalnie podpisany `build/PaneCord.app`.

## Weryfikacja

- Prawdziwe, niewymagające autoryzacji połączenia Swift URLSession → UniFFI → Rust → Discord: skompresowane HELLO i uzyskanie QR. Testy opt-in: `PANECORD_NETWORK_TESTS=1 ./scripts/swiftw test --package-path app/PaneCordCore`.
- Test protokołu QR z szyfrowanym wyzwaniem, biletem i tokenem; odrzucenie błędnego fingerprintu; CAPTCHA nie staje się tokenem; anulowanie.
- Test sesji Swift z kontrolowanym serwerem: przywrócenie tokena → konto → serwer → kanał → historia → lokalne wylogowanie.
- Testy regresji: powrót do kanału, równoległa nawigacja, wiadomość gateway podczas pobierania historii, anulowanie oczekujących POST i limitów po wylogowaniu.
- Wstępny błąd nonce proof (odsyłanie skrótu zamiast surowych odszyfrowanych bajtów w base64URL) odtworzono przeciw serwerowi Discorda, zablokowano testem i naprawiono. Po poprawce prawdziwy handshake QR przechodzi.
- Ekran logowania uruchomiono i obejrzano w natywnym oknie macOS.
- Council Sol wskazał cztery błędy w nawigacji/historii/anulowaniu; poprawiono je i dodano testy. Opus nie znalazł błędów w kryptografii QR. Wskazane problemy Keychain, cofnięcia tokena, ponawiania i błędów UI zostały poprawione.

## Granice weryfikacji i brakujące funkcje

- Użytkownik potwierdził udane logowanie QR na rzeczywistym koncie i wczytanie wiadomości. Potwierdził również braki avatarów, ikon, folderów, kolejności DM i obecności — to bieżący priorytet.
- Logowanie QR wymaga już zalogowanej aplikacji mobilnej. Natywny login hasłem/MFA oraz obsługa CAPTCHA w aplikacji pozostają do implementacji.
- Brak trwałego cache SQLite, pełnych uprawnień, read states, aktualizacji nawigacji po READY, kompletnej obsługi subskrypcji dużych gildii i READY_SUPPLEMENTAL.
- Brak wysyłania załączników, pełnego renderowania mediów/markdown, edycji i usuwania, reakcji, wątków, wyszukiwania, voice/video, powiadomień i pełnej listy członków. Istniejące kontrolki demonstracyjne nie oznaczają obsługi tych funkcji.
- Rdzeń nie udaje Safari: obecny IDENTIFY ma jawną nazwę PaneCord. Nie zmierzono zgodności fingerprintu TLS z Safari.
- `system_event` nadal tylko loguje. Aplikacja nie jest notaryzowana ani podpisana Developer ID, tylko lokalnie ad hoc.
