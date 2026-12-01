# CleanPro i Drop Admin — wdrożenie testowe

Sklep zapisuje w Supabase pozycje, wybraną dostawę i metodę płatności, opłaty, rabat i wartość zamówienia. Checkout zapisuje fikcyjne dane odbiorcy w oddzielnej tabeli. Dane dostawy odczyta wyłącznie administrator. Dane odbiorcy nie są zapisywane w localStorage ani sessionStorage. Wszystkie metody płatności są symulowane i zachowują status `pending`. Administrator może przeprowadzić zapisane zamówienie testowe przez kolejne etapy realizacji. Historia zawiera poprzedni i nowy status, czas oraz UUID administratora.

## Supabase

- Projekt testowy ma ref `uxyqmwhnthlgzkfgszav`. Migrację `20261127222235_cleanpro_staging_orders.sql` zapisano w historii tego projektu. Numery czterech wcześniejszych migracji w repozytorium różnią się od numerów w historii zdalnej. Nie uruchamiaj ponownie migracji bazowych w istniejącym projekcie.
- Panel używa publicznego klucza i zalogowanego użytkownika z listy `drop_private.admins`. Członkostwo nadaje wyłącznie operator testowej bazy. Do przeglądarki nigdy nie trafia klucz serwerowy.
- `supabase/tests/order_integration.sql` tworzy syntetyczne dane w transakcji i wykonuje `rollback`. Sprawdza ceny, duplikaty, odrzucanie błędów, reguły statusów, historię i dostęp konta bez uprawnień.

## Vercel Preview

1. Dla gałęzi `staging/cleanpro-order-integration` użyj wdrożenia **Preview** z aktywnym Vercel Deployment Protection. Nie promuj wdrożenia do Production. Korzystaj z adresu Preview wygenerowanego dla commita lub gałęzi.
2. Ustaw poniższe zmienne w zakresie **Preview** tej gałęzi, a następnie przebuduj Preview.

   | Zmienna | Wartość |
   | --- | --- |
   | `DROP_STAGING_WEB_CHECKOUT` | `enabled` |
   | `DROP_STAGING_SUPABASE_URL` | `https://uxyqmwhnthlgzkfgszav.supabase.co` |
   | `DROP_STAGING_SERVICE_KEY` | Klucz serwerowy wyłącznie testowego projektu Supabase w zmiennych serwerowych Vercel |

   Trasa wymaga systemowych zmiennych Vercel `VERCEL_ENV` oraz `VERCEL_URL` lub `VERCEL_BRANCH_URL`. Trasa `/api/checkout-test` pozostaje dostępna tylko w Preview z oddzielną flagą `DROP_STAGING_CHECKOUT` i tokenem testowym. Sklep korzysta z `/api/checkout`.

3. Uruchom `node --test tests/*.test.cjs`. W Preview złóż zamówienie przy użyciu fikcyjnych danych, sprawdź identyczny UUID i kwotę w Drop Admin, zmień kolejno statusy i zweryfikuj historię. Płatność ma pozostać w statusie `pending`.
4. Aby wyłączyć zapis z podglądu, usuń flagę `DROP_STAGING_WEB_CHECKOUT` i przebuduj Preview. Publiczny adres produkcyjny i dotychczasowe dane pozostają niezależne od tej gałęzi.


## Wysyłka testowa w Drop Admin

W szczegółach zamówienia CleanPro wybierz osobę realizującą wysyłkę. Przy wysyłce własnej zapisz przewoźnika i numer śledzenia. Przy wysyłce przez dostawcę zapisz również numer zlecenia nadany przez dostawcę. Możesz zapisać sam wybór sposobu realizacji i uzupełnić pozostałe pola później. Status „Wysłane” wymaga kompletu danych.

W panelu widnieją historia zmian danych wysyłki i historia zmian statusu. Scenariusze testowe nie generują etykiet ani zleceń w systemach dostawców. Używaj fikcyjnych numerów śledzenia i zleceń. Test bazy znajduje się w `supabase/tests/shipping_routes.sql`.

Przy zamówieniach testowych zapisanych z danymi odbiorcy Drop Admin pokazuje informacje potrzebne do dostawy. Dla wysyłki przez dostawcę możesz skopiować tekst zlecenia oznaczony jako testowy. Panel nie przekazuje danych dostawcy automatycznie. Test bazy znajduje się w `supabase/tests/delivery_details.sql`.

## Stripe Sandbox w Preview

Stripe Checkout obsługuje testową kartę w PLN. Pozostałe metody sklepu pozostają symulacjami. Płatność testowa kartą nie może wejść do realizacji przed potwierdzeniem Stripe. Pobranie zachowuje dotychczasową ścieżkę. Sklep przekazuje Stripe kwotę z Supabase i identyfikator zamówienia. Formularz Stripe obsługuj wyłącznie danymi testowymi.

W dedykowanym Stripe Sandbox utwórz przeznaczony do niego webhook dla `payment_intent.succeeded`, `checkout.session.expired` i `charge.refunded`. Endpoint w tej wersji to `/api/stripe-webhook`. Stripe musi mieć autoryzowaną ścieżkę do endpointu na chronionym Preview. Podczas testu można przekazać zdarzenia przez Stripe CLI i lokalny serwer funkcji z konfiguracją testową. Nie wyłączaj ochrony całego Preview dla webhooka.

Po przygotowaniu odbioru zdarzeń zapisz poniższe zmienne serwerowe wyłącznie dla Preview gałęzi testowej i przebuduj podgląd.

| Zmienna | Wartość |
| --- | --- |
| `DROP_STRIPE_SECRET_KEY` | Serwerowy klucz dedykowanego sandboxa, od `sk_test_` lub `rk_test_` |
| `DROP_STRIPE_WEBHOOK_SECRET` | Sekret podpisu używanego endpointu, od `whsec_` |
| `DROP_STRIPE_SANDBOX` | `enabled` |

Przetestuj kartę sukcesu, powrót po anulowaniu i wygaśnięcie sesji, ponowne dostarczenie tego samego zdarzenia oraz pełny zwrot z panelu Stripe Sandbox. Płatność jest oczekująca po powrocie z nieopłaconej sesji do czasu jej wygaśnięcia. Zwroty częściowe nie zmieniają statusu na „Zwrot”. Testy automatyczne: `node --test tests/*.test.cjs` i `supabase/tests/stripe_sandbox.sql`.

## Operacje Drop Admin

Gałąź `staging/drop-admin-operations` służy do testów panelu. Używa dotychczasowego testowego projektu Supabase.
W osobnym Preview zmienne checkoutu i Stripe z gałęzi `staging/cleanpro-order-integration` nie są dziedziczone.
Test checkoutu bez płatności wykonuj w istniejącym Preview checkoutu lub uruchom scenariusz SQL.
Po migracji uruchom `supabase/tests/drop_admin_operations.sql` w testowej bazie. Test wycofuje fikcyjne dane.

- Lista zamówień zawiera do 50 pozycji na stronie. Filtry działają na całej liście. Wyszukiwanie obsługuje cały numer lub jego fragment.
- Wysyłka własna i przez dostawcę korzysta z tych samych pól i historii we wszystkich sklepach. Panel nie zamawia przewozu ani etykiet.
- Zwroty i reklamacje mają historię decyzji. Akceptacja zgłoszenia nie wykonuje przelewu i nie zmienia zapasu.
- Stany są utrzymywane per sklep i SKU, z ręcznymi ruchami i historią. Magazyn nie rezerwuje sztuk w checkout.
- Rentowność w PLN obejmuje rozpoznane płatności, zwroty i zapisane koszty. Oczekujące kwoty są pokazywane osobno. Wpis zwrotu służy do rozliczenia kwoty, bez wywołania systemu płatności.
- Panel zapisuje wewnętrzne powiadomienia o zamówieniach, zgłoszeniach i zejściu stanu do progu. Oznaczenia przeczytania są przypisane do administratora. Lista pokazuje 50 najnowszych wpisów na sklep.

### Kolejka „Do obsłużenia”

Na ekranie głównym panel pokazuje nowe zamówienia, braki w danych wysyłki
zamówień w realizacji oraz zamówienia z niezamkniętymi zwrotami lub reklamacjami.
Możesz wybrać sklep albo wyświetlić wszystkie. Każda sekcja ma osobny licznik
i pokazuje 15 najstarszych pozycji na stronie. Zamówienie z kilkoma zgłoszeniami
widnieje w tej sekcji raz, z liczbą zgłoszeń. Zapis statusu, wysyłki lub zgłoszenia
odświeża kolejkę. Przycisk „Odśwież kolejkę” pobiera zmiany od innych operatorów.

Test kategorii, stronicowania, filtrów i uprawnień znajduje się w
`supabase/tests/drop_work_queue.sql`.

### GardenPro w Drop Admin

GardenPro korzysta z osobnego repozytorium i chronionego podglądu Vercel
gałęzi `staging/drop-admin-integration`. Testowy checkout zawsze przypisuje
zamówienie do GardenPro, sprawdza cenę w katalogu i używa fikcyjnego odbiorcy.
Źródłowy UUID zamówienia jest unikatowy w obrębie sklepu. Wyszukiwanie w panelu
obsługuje ten numer i wewnętrzny UUID. Starsze zamówienia bez numeru źródłowego
wyświetlają dotychczasowy identyfikator.

Podgląd używa zmiennych `GARDENPRO_TEST_CHECKOUT_KEY`,
`GARDENPRO_TEST_SUPABASE_URL` i `GARDENPRO_TEST_SUPABASE_PUBLISHABLE_KEY`.
W bazie zostaje skrót sekretu przypisanego do GardenPro. Opłaty i dostawa
pozostają symulacjami. Scenariusz testowy znajduje się w
`supabase/tests/multistore_checkout.sql`.

### Gotowość do wysyłki

Status „Wysłane” wymaga rozliczonej płatności lub zamówienia za pobraniem,
kompletnych danych odbiorcy, sposobu realizacji, przewoźnika i numeru śledzenia.
Dla zamówień zapisanych w nowym formularzu dostawcy trzeba też przypisać
dostawcę sklepu i potwierdzić przekazanie z numerem zlecenia. Sprawdzenie na serwerze obowiązuje
niezależnie od interfejsu. „Gotowe do wysyłki” obejmuje kompletne zamówienia
w realizacji, a zablokowane wpisy pokazują powód. Płatności w scenariuszach
SQL są symulowane, bez operatora płatności.

Scenariusz znajduje się w `supabase/tests/shipping_readiness.sql`.

### Podgląd e-maili do klientów

„Wiadomości” w szczegółach zamówienia pokazują w historii testową treść,
markę nadawcy, odbiorcę, temat i datę zapisu. Pierwszy podgląd powstaje przy
zapisie danych odbiorcy z checkoutu. Drugi powstaje po zapisaniu statusu
„Wysłane”. Powtórzenia są blokowane osobno dla każdego zdarzenia i zamówienia.
Wiadomość o paczce zawiera przewoźnika i numer śledzenia, a dla InPost i DPD
także oficjalny adres strony śledzenia. Historia powstaje
dla zdarzeń po migracji, bez odtwarzania dawnych e-maili.

### Wysyłka testowa przez Resend

W chronionym Preview gałęzi `staging/cleanpro-order-integration` otwórz
szczegóły zamówienia, rozwiń „Wiadomości” i wybierz „Wyślij testowo” przy
wybranym podglądzie. Wysyłka wymaga sesji administratora. Każda wiadomość ma
oznaczenie [TEST] i trafia wyłącznie na `akcesoriapro@gmail.com`. Marka
nadawcy pochodzi z podglądu zamówienia danego sklepu.

Transport używa serwerowego `RESEND_API_KEY` z Vercel. Domyślny adres nadawcy
`onboarding@resend.dev` obsługuje wysyłkę do adresu konta Resend. Opcjonalny
`DROP_MAIL_FROM` wskazuje adres w istniejącej zweryfikowanej domenie.
Aby zapobiec dopłatom, transport wymaga potwierdzenia wolnego miejsca w planie
Free przez `GET /usage`. Ten odczyt wymaga klucza Resend z pełnym dostępem.
Gdy odczyt limitu się nie powiedzie lub zabraknie miejsca, transport wstrzyma
wysyłkę.

Po dodaniu do kolejki treść i odbiorca są zapisywani wraz z próbami wysyłki.
Worker Supabase ponawia błędy przejściowe z opóźnieniem, także przy zamkniętym
panelu. Po usunięciu problemu z odczytem limitu
przycisk „Ponów wysyłkę testową” wznawia ten sam wpis, jeśli wszystkie
poprzednie próby zakończyły się przed wywołaniem wysyłki.
Każde zdarzenie zamówienia może zostać
przyjęte raz. Po maksymalnie czterech próbach lub upływie okna ponowień status
wymaga sprawdzenia w historii. „Przyjęta przez Resend” oznacza odpowiedź
dostawcy z identyfikatorem wiadomości.

Testy są w `supabase/tests/customer_mail_previews.sql`,
`supabase/tests/customer_mail_delivery.sql` i `tests/customer-mail.test.cjs`.

### Ustawienia realizacji sklepu

W „Operacje sklepu” wybierz sklep i otwórz „Ustawienia realizacji”. Domyślny
sposób realizacji, przewoźnik i opcjonalny dostawca są zapisywani przy nowych
zamówieniach z danymi dostawy. Wcześniejsze zamówienia zachowują zapisane dane.
Adres nadawcy, adres zwrotów i adres e-mail obsługi są widoczne w panelu.

W szczegółach zamówienia „Dane realizacji sklepu” pokazują aktualne
ustawienia. Przycisk „Użyj ustawień sklepu” uzupełnia puste pola realizacji.
Dostawcę dodajesz w rejestrze tego sklepu. W szczegółach zamówienia możesz
przypisać go i zapisać numer zlecenia oraz faktyczne przekazanie. Formularz
przechowuje jeden numer śledzenia i przewoźnika na zamówienie.

„Do obsłużenia” pokazuje opóźnione wysyłki. Domyślny próg to 48 godzin. Dla
nowych zamówień gotowych do rozpoczęcia realizacji czas liczy się od złożenia
zamówienia, a w trakcie realizacji od ostatniego przejścia do tego statusu.
Jeśli starsze zamówienie nie ma wpisu w historii, podstawą jest data złożenia.

Punkty rozszerzenia dla przyszłych adapterów to UUID zamówienia, identyfikator
sklepu i UUID dostawcy oraz operacje zapisu danych wysyłki i przejść statusu.
Zapis wymaga aktualnej rewizji, a przejście do „Wysłane” sprawdza te same
warunki dla obu tras. Numer zlecenia dostawcy i numer śledzenia to referencje
zewnętrzne. Przed podłączeniem dostawcy lub przewoźnika trzeba przypisać jego
identyfikatory do tych rekordów i ustalić klucz deduplikacji zdarzeń adaptera.
Statusy integracji powinny przechodzić przez istniejące reguły i historię.

Testy są w `supabase/tests/logistics.sql` i
`supabase/tests/store_fulfillment_settings.sql`.

### Komunikacja i HTML 2.2

W Drop Admin otwórz **Komunikacja** i wybierz sklep. **Szablony** pokazują podgląd
przykładowy lub zapisane dane rzeczywistego zdarzenia. Wysyłka testowa korzysta
z wybranego zdarzenia i trafia wyłącznie na `akcesoriapro@gmail.com`.
**Ustawienia sklepu** obejmują branding, kontakt, zdjęcia wg SKU i opcjonalny
link do oceny zakupów. **Automatyzacja** steruje przyszłymi zdarzeniami.
**Historia wysyłek** pokazuje 50 najnowszych wpisów z wersją i błędem.
**Statystyki** obejmują wszystkie wpisy w kolejce danego sklepu.

Krótki numer jest nadawany z jednej sekwencji i pozostaje stały.
Checkout i Drop Admin zachowują dotychczasowe UUID oraz numery źródłowe.
Migracja nadaje istniejącym zamówieniom krótkie numery bez ponownego
tworzenia wiadomości. Status dostawy pobraniowej jest niezależny od
statusu płatności.

Zdarzenie i nowy wpis kolejki powstają w tej samej transakcji. Proces opisany
poniżej przetwarza gotowe wpisy i ponawia błędy przejściowe przy zamkniętym
panelu. Nadal obowiązują autoryzacja administratora dla ręcznych akcji,
blokada odbiorcy i sprawdzenie bezpłatnego limitu Resend.

Wersje HTML 2.0 i 2.1 pozostają dostępne dla zapisanych wpisów. HTML 2.2
zapisuje dane z chwili zdarzenia, a przed pierwszą próbą utrwala temat,
tekst i HTML. Zmiana konfiguracji sklepu oraz retry nie zmieniają zapisanej
treści. Testy znajdują się w `supabase/tests/communication_22.sql`
oraz `tests/customer-mail.test.cjs`.

### Automatyczna kolejka Preview przy zamkniętym panelu

W dedykowanym projekcie testowym Supabase zadanie `drop-preview-mail-worker`
sprawdza kolejkę co minutę. Gdy wiadomość jest gotowa lub wymaga sprawdzenia
dostarczenia, wywołuje Edge Function przez HTTPS. Tryb wysyłki automatycznej
jest odczytywany z ustawień konkretnego sklepu. Odznaczenie zdarzenia wstrzymuje
jego automatyczne wpisy oczekujące. Włączenie nie odtwarza pominiętych zdarzeń.

Build chronionej gałęzi Preview synchronizuje istniejący `RESEND_API_KEY`
z zaszyfrowanym Vault w testowym Supabase. Edge Function uwierzytelnia wywołanie
osobnym losowym tokenem z Vault. Cron używa bezpośredniego HTTPS, aby token
nie był zapisywany w tabeli żądań. Przy rotacji klucza przebuduj Preview.
Produkcja oraz pozostałe gałęzie nie uruchamiają synchronizacji.

Nieudane próby mają odstępy. Po wyczerpaniu automatycznych prób panel pozwala
na ręczne ponowienie tylko wtedy, gdy jest bezpieczne. Każdy retry zachowuje
identyfikator Resend, nadawcę, wersję, temat i utrwaloną treść. Wpis już przyjęty
przez Resend nie jest ponawiany. Status „Dostarczona” wymaga zdarzenia
`delivered` z API Resend. Jeśli w ciągu 24 godzin brakuje potwierdzenia, panel
pokazuje nieznany stan. Starsze wpisy zachowują historię przyjęcia.
Alerty błędów i opóźnionej kolejki są widoczne w Drop Admin.

Testy kolejki to `supabase/tests/mail_background.sql` i
`tests/mail-background.test.cjs`. Integracja i scenariusze płatności oraz
zwrotów pozostają do weryfikacji po wyborze docelowego operatora.

### Centrum finansowe w Preview

Osobna pozycja w nawigacji panelu prowadzi do podsumowania, rentowności
zamówień, produktów i sklepów, marketingu, rejestru oraz konfiguracji.
Rozliczenie jest też w szczegółach zamówienia. Moduł korzysta z istniejącego
rejestru pozycji finansowych i dedykowanej bazy Preview.

- Przychód i koszty bezpośrednie raportujemy dla zamówień z wybranego okresu.
  Przepływy pieniężne, wydatki kampanii i koszty wspólne są filtrowane według
  daty operacji w rejestrze. Daty są liczone w strefie Europe/Warsaw.
- Sklep ustala rozpoznanie przychodu po pełnym odnotowanym wpływie, nadaniu
  albo dostarczeniu. Wartość zamówienia brutto, potwierdzone wpływy i zwroty
  są niezależnymi miarami. Zmiana statusu płatności bez wpisu wpływu pozostawia
  brak w rozliczeniu. Pozycje wpływu i zwrotu są wyłącznie ewidencyjne.
- Podane stawki VAT służą do wyliczenia części podatku z kwoty brutto.
  Można wprowadzić dokładną wartość VAT zamówienia. Przy zwrocie VAT
  sprzedaży jest proporcjonalny do skorygowanej kwoty brutto. Ewidencja i
  porównania korzystają z PLN zgodnie z walutą istniejącego checkoutu.
- Cena SKU zapisana przy dodaniu pozycji do zamówienia jest historyczna.
  Starsze zamówienia można uzupełnić, a korekty zapisują poprzedni koszt,
  uzasadnienie i administratora. Zakupy magazynowe pozostają w rejestrze.
  Koszt zużytego towaru trafia do wyniku przez koszt konkretnego zamówienia.
- Brak danych, koszt szacowany i nieważne sprawdzenie rozliczenia blokują
  potwierdzony wynik zamówienia. Zmiana kosztu wymaga ponownego sprawdzenia.
  Wynik operacyjny jest wstępny i oparty na kosztach wspólnych wpisanych do
  rejestru, przed podatkiem dochodowym. Dostawa, pakowanie, prowizje, reklama
  i reklamacje są kosztami zmiennymi również przy zapisie na poziomie sklepu.
  Abonamenty i inne koszty wspólne obciążają wynik operacyjny.
  Filtry SKU lub statusu nie przypisują
  całych kosztów wspólnych do podzbioru zamówień.
- Rentowność wariantu jest liczona per SKU i sklep. Przychód oraz koszty
  wspólne zamówienia dzielimy wg wartości pozycji przed rabatem. Koszt
  towaru pochodzi z konkretnej pozycji. Łączna pozycja kosztu towaru
  bez rozbicia per SKU pozwala rozliczyć zamówienie.
- Kampanie łączymy po nazwie w obrębie sklepu. CPA i ROAS odnoszą się do
  przypisanych zamówień z rozpoznanym przychodem netto. Opcjonalna
  alokacja budżetu wg przychodu wykorzystuje ten sam budżet niezależnie
  od filtrów zamówień. W wyniku sklepu budżet jest odejmowany jednokrotnie.
- Import CSV jest atomowy dla 1–200 wierszy. Użyj wzoru z panelu. Dla kosztu
  wymagana jest jawna kwota VAT, w tym 0, gdy dotyczy. Wpisy powiązane z
  zamówieniem wymagają UUID zamówienia. Przy jednym imporcie zaksięguj wpływ
  przed odnotowanym zwrotem. Ponowny import tej samej referencji i treści
  jest bezpieczny. Wycofanie wymaga uzasadnienia i zostawia wpis w historii.
- Przyszłe integracje powinny zapisywać pozycje w tym samym rejestrze z
  referencją źródłową, typem, datą, sklepem i opcjonalnym UUID zamówienia.
  Kwota i referencja wraz z zakresem sklepu tworzą podstawę uzgodnienia
  i ochrony przed duplikatami. Dostęp integracji wymaga osobnego zakresu
  uprawnień. Moduł obecnie obsługuje wpisy ręczne i CSV.

Testy obliczeń i RLS są w `supabase/tests/finance_center.sql`. Testy CSV
uruchamia `node --test tests/drop-finance.test.cjs`. Test responsywności
i formularzy korzysta z lokalnego Playwrighta i symulowanego API.
Uruchom `node tests/browser/drop-finance.cjs` z katalogu repozytorium.
Ścieżki lokalnego Playwrighta i Chromium można wskazać przez
`DROP_PLAYWRIGHT_MODULE` oraz `DROP_CHROMIUM_PATH`.
