# Messenger – natywna aplikacja na macOS

- **Silnik** (`engine/`, Go): łączy się bezpośrednio z serwerami Messengera przez otwartoźródłową bibliotekę
  [mautrix-meta](https://github.com/mautrix/meta), tę samą, której używa Beeper. Obsługuje szyfrowane czaty
  (E2EE), historię, zdjęcia, filmy, głosówki, reakcje, edycję, usuwanie, odpowiedzi i statusy przeczytania.
  Zamiast serwera Matrix (jak w Beeperze) wszystko trafia do lokalnej bazy SQLite na tym Macu.
- **Aplikacja** (`app/`, SwiftUI): natywny interfejs, powiadomienia systemowe i licznik na Docku.

Dane (sesja, wiadomości, media) leżą w `~/Library/Application Support/local.messenger.native/`.
Log silnika: `engine.log` w tym samym folderze.

## Budowanie

Wymagania: macOS 15 lub nowszy na Macu z Apple Silicon, Xcode oraz Go 1.26+ (`brew install go`).

```bash
git clone https://github.com/ksiemionek/messenger-mac.git native
cd native
./scripts/setup-vendor.sh   # pobiera mautrix-meta do ../vendor-src/meta i nakłada łatki z vendor-patches/
./build.sh                  # buduje build/Messenger.app
./build.sh install          # albo: buduje i instaluje do /Applications
```

Przy pierwszym uruchomieniu zaloguj się na swoje konto Facebooka w oknie aplikacji. Jeśli masz
szyfrowane czaty, aplikacja poprosi o PIN do historii wiadomości, żeby wczytać starsze rozmowy.

## Licencja

Silnik linkuje [mautrix-meta](https://github.com/mautrix/meta) (AGPL-3.0), więc cały projekt jest na AGPL-3.0 – zob. `LICENSE`.
Nieoficjalny klient: korzystanie z niego może naruszać regulamin Meta.

## Skróty

- Enter: wyślij, Shift+Enter: nowa linia, Esc: anuluj odpowiedź/edycję
- ⌘F: szukaj czatów i wiadomości we wszystkich rozmowach, ⇧⌘F: szukaj w otwartej rozmowie
- ⌥⌘↑/↓: poprzedni/następny czat, ⇧⌘U: oznacz jako nieprzeczytane
- Kliknij wiadomość: godzina wysłania; kliknij zdjęcie: podgląd (szczypnięcie lub dwuklik powiększa)
- Emotikony typu :( i <3 zamieniają się na emoji przy wysyłaniu (do wyłączenia w Ustawieniach)
- Najedź na wiadomość: reakcja, odpowiedź, więcej (edycja, usuwanie, kopiowanie)
- Przeciągnij pliki na rozmowę, żeby je wysłać
