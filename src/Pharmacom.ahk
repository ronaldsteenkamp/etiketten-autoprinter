; =====================================================================
; Pharmacom: verbinding, uitlezen en de afzonderlijke stappen
;
; Elke stap controleert zelf of hij gelukt is (via de Java Access Bridge)
; en stuurt alleen toetsen als Pharmacom het actieve venster is. Er wordt
; nergens gegokt.
; =====================================================================

class Ph {
    ; Testmodus (tests\Test met nep-Pharmacom.cmd): de nep-Pharmacom draait in jjs.exe
    static Win := "Pharmacom ahk_exe " (EnvGet("ETIKETTEN_TEST") != "" ? "jjs.exe" : "javaw.exe")
    static Hwnd := 0, Pid := 0, JreBin := "", Verbonden := false

    ; Kolommen waaraan de tabellen herkend worden (reguliere expressies op de
    ; kolomkop). Sleutel = naam die de app intern gebruikt.
    static BufferKoppen := Map("naam", "i)^Pati", "patnr", "i)^Pat\.?\s*nr", "ontslag", "i)^Ontslag", "gebdatum", "i)^Geb")
    ; De medicatiehistorie bestaat uit twee tabellen naast elkaar (zelfde
    ; regels): links Laatste V/A + Etiketnaam, rechts Labeler, CF, Ap, ...
    ; (Labeler is nodig om hem niet te verwarren met de tabel in
    ; Receptverwerking, die ook Ap, Th. einddatum en Herhaal info heeft.)
    static HistorieKoppen := Map("labeler", "i)^Labeler", "ap", "i)^Ap\W*$", "einddatum", "i)^Th\.?\s*einddatum", "herhaal", "i)^Herhaal")
    static EtiketKoppen := Map("etiket", "i)^Etiket")
    ; (Het patroon voor "ASB: Deelbaar" staat in Regels.DeelbaarPatroon.)
    ; Label rechtsonder, bijv. "AN - RS - 183": eerste deel = ingelogde apotheek
    static ApotheekPatroon := "^\s*([A-Za-z0-9]{1,4})\s*-\s*\S+\s*-\s*\S+\s*$"

    ; Bitness van de Java van Pharmacom (32 of 64; 0 = onbekend), per proces
    ; onthouden. De laatst bekende staat ook in de toestand van deze computer:
    ; updates kiezen daarmee de 32- of 64-bit versie van de app.
    static Bits := 0, BitsPid := 0
    static AppBits := A_PtrSize * 8

    static LeesBits() {
        if this.BitsPid != this.Pid {
            this.BitsPid := this.Pid
            this.Bits := ProcesBits(this.Pid)
            if this.Bits && this.Bits != Staat.Lees("App", "PharmacomBits", "")
                Staat.Schrijf(this.Bits, "App", "PharmacomBits")
        }
        return this.Bits
    }

    ; Zoekt Pharmacom en maakt verbinding. Geeft de status terug:
    ; "ok", "jab" (koppeling uit), "bits" (Pharmacom heeft de andere bitness
    ; dan deze app) of "geen".
    static Verbind() {
        Hwnd := WinExist(this.Win)
        if !Hwnd {
            this.Verbonden := false
            return "geen"
        }
        this.Hwnd := Hwnd
        try {
            this.Pid := WinGetPID(Hwnd)
            SplitPath WinGetProcessPath(Hwnd), , &Dir
            this.JreBin := Dir
        } catch {
            this.Verbonden := false
            return "geen"
        }
        ; De koppeling werkt alleen met een app van dezelfde bitness als de Java
        ; van Pharmacom (de bridge-DLL moet in deze app geladen worden)
        if (B := this.LeesBits()) && B != this.AppBits {
            this.Verbonden := false
            return "bits"
        }
        this.Verbonden := Jab.Koppel(Hwnd, this.JreBin)
        if this.Verbonden && this.VmHwnd != Hwnd {
            ; Nummer van de Java-omgeving van Pharmacom (voor JavaAfgesloten)
            R := Jab.VanVenster(Hwnd)
            this.Vm := R ? R.vm : 0, this.VmHwnd := R ? Hwnd : 0
            if R
                Jab.Release(R.vm, R.ac)
        }
        return this.Verbonden ? "ok" : "jab"
    }

    ; Melding van de koppeling: een Java-programma is afgesloten. Is dat
    ; Pharmacom, dan direct de verbinding vergeten en een lopende ronde
    ; stoppen (niet pas bij de volgende stap of controle).
    static Vm := 0, VmHwnd := 0

    static JavaAfgesloten(Vm) {
        if !this.Vm || Vm != this.Vm
            return
        Log("Pharmacom is afgesloten (melding van de koppeling)" (Ronde.Bezig ? ": ronde wordt gestopt" : ""))
        this.Vm := 0, this.VmHwnd := 0, this.Verbonden := false
        this.VergeetBuffer()
        Inst.ApotheekBevestigd := false
        if Ronde.Bezig {
            Ronde.Fout("P01", "Pharmacom is afgesloten")
            Ronde.Stoppen := true
        }
    }

    ; Het instellingenbestand van de Java Access Bridge. Java leest het uit
    ; zijn eigen gebruikersmap (user.home); dat is normaal %USERPROFILE%, maar
    ; Pharmacom kan een andere map meegeven (-Duser.home=...). Dan ook daar.
    static PropsBestanden() {
        Lijst := [EnvGet("USERPROFILE") "\.accessibility.properties"]
        if (Thuis := this.JavaThuis()) != "" && Thuis != EnvGet("USERPROFILE")
            Lijst.Push(Thuis "\.accessibility.properties")
        return Lijst
    }

    static JabPropsAan(Pad := "") {
        if Pad = "" {
            for Bestand in this.PropsBestanden()
                if !this.JabPropsAan(Bestand)
                    return false
            return true
        }
        try Inhoud := FileRead(Pad)
        catch
            return false
        return RegExMatch(Inhoud, "m)^\s*assistive_technologies\s*=.*AccessBridge") > 0
    }

    ; Zet de Java Access Bridge aan (jabswitch, of het instellingenbestand zelf).
    ; Staat hij al aan, dan wordt niets herschreven: de wijzigingsdatum van het
    ; bestand laat dan zien wanneer hij aangezet is (zie KoppelingOnderzoek).
    static KoppelingInschakelen() {
        if this.JreBin = ""
            this.Verbind()
        if this.JabPropsAan()
            return true
        if this.JreBin != "" && FileExist(this.JreBin "\jabswitch.exe") {
            try {
                Code := RunWait('"' this.JreBin '\jabswitch.exe" -enable', , "Hide")
                Log("  jabswitch.exe -enable: exitcode " Code)
            } catch as e
                Log("  jabswitch.exe kon niet gestart worden: " e.Message)
        } else
            Log("  geen jabswitch.exe in de Java-map van Pharmacom")
        for Bestand in this.PropsBestanden()
            if !this.JabPropsAan(Bestand)
                try FileAppend "`nassistive_technologies=com.sun.java.accessibility.AccessBridge`nscreen_magnifier_present=true`n", Bestand, "UTF-8-RAW"
                catch as e
                    Log("  " Bestand " kon niet geschreven worden: " e.Message)
        return this.JabPropsAan()
    }

    ; --- Waarom komt er geen verbinding? ------------------------------------
    ; Gaat langs wat de app kan zien en geeft {regels: [...], oorzaak: "..."}.
    ; Oorzaak is "" als niets bijzonders gevonden is.
    static KoppelingOnderzoek() {
        R := [], Oorzaak := ""
        for Bestand in this.PropsBestanden() {
            Tijd := FileExist(Bestand) ? FileGetTime(Bestand, "M") : ""
            R.Push("Instellingenbestand: " Bestand ": " (Tijd = "" ? "bestaat niet" : (this.JabPropsAan(Bestand) ? "koppeling aan" : "koppeling uit") ", gewijzigd " FormatTime(Tijd, "dd-MM-yyyy HH:mm:ss")))
        }
        if (Thuis := this.JavaThuis()) != ""
            R.Push("Pharmacom gebruikt een eigen gebruikersmap: " Thuis)
        if !this.Pid || this.JreBin = "" || !WinExist(this.Win) {
            R.Push("Pharmacom: niet gevonden")
            return {regels: R, oorzaak: ""}
        }
        R.Push("Java-map: " this.JreBin)
        Bestanden := ""
        for Naam in ["jabswitch.exe", "WindowsAccessBridge-32.dll", "WindowsAccessBridge.dll", "WindowsAccessBridge-64.dll", "JavaAccessBridge-32.dll", "JavaAccessBridge.dll"]
            Bestanden .= (Bestanden != "" ? ", " : "") Naam " " (FileExist(this.JreBin "\" Naam) ? "ja" : "nee")
        R.Push("  " Bestanden)
        try {
            if RegExMatch(FileRead(this.JreBin "\..\release"), 'm)^JAVA_VERSION="?([^"\r\n]+)', &M)
                R.Push("Java-versie: " M[1])
        }
        Bits := ProcesBits(this.Pid)
        Start := ProcesStart(this.Pid)
        R.Push("Pharmacom: proces " this.Pid (Bits ? ", " Bits "-bit" : "") (Start != "" ? ", gestart " FormatTime(Start, "dd-MM-yyyy HH:mm:ss") : ""))

        ; Gewijzigd = laatste keer dat de koppeling in een bestand gezet is.
        ; Niet met > vergelijken zolang Gewijzigd leeg is: in AutoHotkey v2
        ; geeft dat een TypeError ("Expected a Number but got an empty string").
        Gewijzigd := ""
        for Bestand in this.PropsBestanden()
            if FileExist(Bestand) && (t := FileGetTime(Bestand, "M")) != "" && (Gewijzigd = "" || t > Gewijzigd)
                Gewijzigd := t
        DllAanwezig := false
        for Naam in Jab.Dlls
            DllAanwezig := DllAanwezig || FileExist(this.JreBin "\" Naam)
        if Bits && Bits != this.AppBits
            Oorzaak := "Pharmacom draait op " Bits "-bit Java. Deze app is de " this.AppBits "-bit versie en kan daar geen verbinding mee maken. Werk de app bij: hij biedt dan de " Bits "-bit versie aan."
        else if !DllAanwezig
            Oorzaak := "De Java van Pharmacom heeft geen Java Access Bridge (" Jab.Dlls[1] " ontbreekt in " this.JreBin "). Mogelijk is Pharmacom bijgewerkt met een Java zonder deze koppeling; vraag de leverancier of ICT."
        else if !this.JabPropsAan()
            Oorzaak := "De koppeling staat nog uit. Klik op 'Koppeling inschakelen'."
        else if Start != "" && Gewijzigd != "" && Start < Gewijzigd
            Oorzaak := "Pharmacom draait nog vanaf " FormatTime(Start, "HH:mm") ", van voor het inschakelen. Sluit Pharmacom helemaal af (kijk in Taakbeheer of er geen javaw.exe meer draait) en start het opnieuw."
        else
            Oorzaak := "Pharmacom is na het inschakelen gestart, maar Java heeft de koppeling niet geladen. Mogelijk negeert deze Java-versie het instellingenbestand of blokkeert een beleid van de ICT de koppeling."
        R.Push("Oorzaak: " Oorzaak)
        return {regels: R, oorzaak: Oorzaak}
    }

    ; Gebruikersmap die Pharmacom met -Duser.home meegeeft, of ""
    static JavaThuis() {
        static VorigePid := -1, Thuis := ""
        if this.Pid = VorigePid
            return Thuis
        VorigePid := this.Pid, Thuis := ""
        if this.Pid && RegExMatch(ProcesOpdrachtregel(this.Pid), 'i)-Duser\.home=(?:"([^"]+)"|(\S+))', &M)
            Thuis := RTrim(M[1] != "" ? M[1] : M[2], "\")
        return Thuis
    }

    static Buffer() => Jab.ZoekTabel(this.Pid, this.BufferKoppen)

    ; --- Bewaking (elke 3 s) -------------------------------------------------
    ; De gevonden aanschrijfbuffer wordt onthouden, zodat hij niet elke keer
    ; opnieuw gezocht hoeft te worden (± 130 ms). Is hij niet meer zichtbaar
    ; (ander scherm, Pharmacom opnieuw gestart), dan wordt opnieuw gezocht.
    static BufferCache := "", CacheHwnd := 0

    static BufferBewaakt() {
        t := this.BufferCache
        if t && this.CacheHwnd = this.Hwnd {
            Info := Jab.Info(t.vm, t.ac)
            if Info && Jab.Heeft(Info, "showing")
                return t
        }
        this.BufferCache := this.Buffer()
        this.CacheHwnd := this.Hwnd
        return this.BufferCache
    }

    static VergeetBuffer() => this.BufferCache := ""

    ; Staat Pharmacom op het scherm met de aanschrijfbuffer? Afgelezen aan de
    ; venstertitel ("Pharmacom - Aanschrijfbuffer"); heeft de titel geen
    ; schermnaam, dan wordt aangenomen van wel.
    static OpBufferScherm() {
        try return TitelIsBuffer(WinGetTitle(this.Hwnd))
        return false
    }

    ; Kan de app nu in Pharmacom aan de slag (voor een geplande ronde)? Geeft
    ; "" of de reden waarom niet. Een melding of inlogvenster in Pharmacom
    ; schakelt het hoofdvenster uit (WS_DISABLED); de titels van open vensters
    ; komen in de reden.
    static Gereed(BufferNodig := true) {
        try {
            if WinGetStyle(this.Hwnd) & 0x08000000 {
                Titels := ""
                for h in WinGetList("ahk_pid " this.Pid)
                    if h != this.Hwnd && (WinGetStyle(h) & 0x10000000) && (t := Trim(WinGetTitle(h))) != ""
                        Titels .= (Titels != "" ? ", " : "") "'" VeiligeTitel(t) "'"
                return "in Pharmacom staat een melding of venster open" (Titels != "" ? " (" Titels ")" : "")
            }
            if BufferNodig && !this.OpBufferScherm()
                return "Pharmacom staat niet op de aanschrijfbuffer"
            if this.LeesApotheek() = ""
                return "er is niemand ingelogd in Pharmacom (geen apotheek te zien)"
        } catch as e
            return "Pharmacom kon niet gecontroleerd worden (" e.Message ")"
        return ""
    }

    ; Korte "vingerafdruk" van de aanschrijfbuffer, of "" als die niet
    ; zichtbaar is. Snel: aantal regels + eerste en laatste Pat.nr.
    ; Volledig: Pat.nr en ontslagdatum van alle regels.
    static Handtekening(Volledig := false) {
        t := Volledig ? this.Buffer() : this.BufferBewaakt()
        if !t
            return ""
        n := t.Rijen()
        if !Volledig
            return n ":" (n ? t.Cel(0, "patnr") "/" t.Cel(n - 1, "patnr") : "")
        s := n ":"
        loop n
            s .= t.Cel(A_Index - 1, "patnr") "/" t.Cel(A_Index - 1, "ontslag") ";"
        return s
    }


    ; Ingelogde apotheek (bijv. "AN"), of ""
    static LeesApotheek() {
        Tekst := Jab.ZoekLabel(this.Pid, this.ApotheekPatroon)
        return Tekst != "" && RegExMatch(Tekst, this.ApotheekPatroon, &M) ? M[1] : ""
    }

    ; --- Wachten en toetsen ----------------------------------------------
    ; Wacht in kleine stukjes, zodat Stop direct reageert.
    static Wacht(Ms) {
        Eind := A_TickCount + (IsInteger(Ms) ? Ms : 1000)
        while A_TickCount < Eind && !Ronde.Stoppen
            Sleep 20
    }

    ; Focus terugpakken (optie, standaard uit): heeft een venster van een
    ; ander programma (bijv. een melding van Teams) Pharmacom tijdens een
    ; ronde van de voorgrond gehaald, dan Pharmacom (of venster Doel) één keer
    ; terughalen in plaats van te stoppen. Alleen als toetsenbord en muis
    ; geblokkeerd zijn - dan kan de gebruiker het niet zelf gedaan hebben - en
    ; nooit als het venster van de app zelf actief is (dat blijft "stoppen").
    ; Maximaal MaxFocusTerug keer per ronde. True als Pharmacom weer actief is.
    static MaxFocusTerug := 5

    static HaalFocusTerug(Doel := 0) {
        if !Inst.Optie("focusterug") || !Ronde.Bezig || !Invoer.Actief || !Invoer.Volledig
            return false
        if Ronde.FocusTerug >= this.MaxFocusTerug
            return false
        a := WinExist("A")
        try {
            Apid := a ? WinGetPID(a) : 0
            ; Alleen de programmanaam: de titel van een ander programma kan van
            ; alles bevatten (onderwerp van een e-mail, naam in een chat)
            Wie := a ? WinGetProcessName(a) : "geen venster"
        } catch
            Apid := 0, Wie := "onbekend venster"
        if Apid = this.Pid || Apid = ProcessExist() || (Venster.Hwnd && a = Venster.Hwnd)
            return false
        Ronde.FocusTerug++
        Doel := Doel ? "ahk_id " Doel : "ahk_pid " this.Pid
        try WinActivate Doel
        Ok := WinWaitActive(Doel, , 2) != 0
        Log("  focus " (Ok ? "teruggehaald" : "NIET teruggehaald") " van " Wie " (" Ronde.FocusTerug " van " this.MaxFocusTerug ")")
        if Ok
            this.Wacht(150)
        return Ok
    }

    ; Verstuurt een toets, maar alleen als er niet gestopt is en Pharmacom
    ; (of een venster van Pharmacom zelf) actief is. Doel = het venster dat
    ; actief moet zijn (bijv. het dossier): is een ander venster actief, ook
    ; een venster van Pharmacom zelf (een melding), dan geen toets.
    static Stap(Toets, Ms, Label, Doel := 0) {
        if Ronde.Stoppen
            return Ronde.Fout("G01", "gestopt door gebruiker", false)
        if !WinActive("ahk_pid " this.Pid) && !this.HaalFocusTerug(Doel) {
            ; Op het venster van de app geklikt (bijv. Stop) = stoppen
            if Venster.Hwnd && WinActive("ahk_id " Venster.Hwnd)
                return Ronde.Fout("G01", "gestopt door gebruiker", false)
            return Ronde.Fout("P02", "Pharmacom was niet meer het actieve venster", false)
        }
        if Doel && !WinActive("ahk_id " Doel) {
            this.LogToestand("ander venster dan het dossier")
            return Ronde.Fout("P03", "het dossier was niet meer het actieve venster", false)
        }
        Send Toets
        Log("  " Label)
        this.Wacht(Ms)
        return true
    }

    ; Wacht tot de eerste tabel van Lijst er is; geeft dan alle gevonden
    ; tabellen (array, zie Jab.ZoekTabellen), of "" na Timeout. Alleen =
    ; alleen in dit venster zoeken (zie Jab.Doorzoek).
    static WachtOpTabellen(Lijst, Timeout, Alleen := 0) {
        Eind := A_TickCount + Timeout
        loop {
            if Ronde.Stoppen
                return Ronde.Fout("G01", "gestopt door gebruiker", "")
            T := Jab.ZoekTabellen(this.Pid, Lijst, Alleen)
            if T[1]
                return T
            if A_TickCount > Eind
                return ""
            this.Wacht(60)
        }
    }

    static WachtOpTabel(Koppen, Timeout) {
        Eind := A_TickCount + Timeout
        loop {
            if Ronde.Stoppen
                return Ronde.Fout("G01", "gestopt door gebruiker", 0)
            if t := Jab.ZoekTabel(this.Pid, Koppen)
                return t
            if A_TickCount > Eind
                return ""
            this.Wacht(60)
        }
    }

    ; Wacht tot een ander venster van Pharmacom actief is dan Voor.
    static WachtOpNieuwVenster(Voor, Timeout) {
        Eind := A_TickCount + Timeout
        loop {
            if Ronde.Stoppen
                return Ronde.Fout("G01", "gestopt door gebruiker", 0)
            a := WinExist("A")
            try {
                Apid := a ? WinGetPID(a) : 0
                if a && a != Voor && Apid = this.Pid
                    return a
                if a && Apid != this.Pid
                    this.HaalFocusTerug()   ; het dossier komt dan mee naar voren
            }
            if A_TickCount > Eind
                return 0
            Sleep 20
        }
    }

    ; --- Selecteren ----------------------------------------------------------
    ; Zet de selectie in tabel t op regel Doel: direct via de koppeling (zoals
    ; een klik) en anders met pijltjestoetsen. t2 = optionele tweede tabel met
    ; dezelfde regels (linkerdeel van de medicatiehistorie). Controleert
    ; daarna of de selectie echt op Doel staat.
    static Selecteer(t, Doel, t2 := "") {
        if t.Selecteer(Doel) {
            this.Wacht(Inst.Wt["SleepNavigatie"])
            if t.Geselecteerd() = Doel && (!t2 || t2.Geselecteerd() = Doel)
                return true
            Log("  selectie via de koppeling klopte niet, verder met pijltjestoetsen")
        } else
            Log("  selecteren via de koppeling lukte niet, verder met pijltjestoetsen")
        return this.Navigeer(t, Doel, t2)
    }

    ; Pijltjestoetsen; controleert na elke toets of de selectie verschoof.
    static Navigeer(t, Doel, t2 := "") {
        Act := t, Ander := t2
        Sel := t.Geselecteerd()
        if t2 && Sel < 0 {
            s2 := t2.Geselecteerd()
            if s2 >= 0
                Act := t2, Ander := t, Sel := s2
        }
        loop Abs(Doel - Sel) + 5 {
            if Sel = Doel
                return true
            SelAnder := Ander ? Ander.Geselecteerd() : ""
            if !this.Stap(Sel < Doel ? "{Down}" : "{Up}", 0, "Pijltjestoets (regel " (Sel + 1) " -> " (Doel + 1) ")")
                return false
            Nieuw := Sel
            Eind := A_TickCount + 1500
            while Nieuw = Sel && A_TickCount < Eind && !Ronde.Stoppen {
                Sleep 20
                Nieuw := Act.Geselecteerd()
                if Nieuw = Sel && Ander {
                    ; Misschien heeft de andere tabel de focus
                    s2 := Ander.Geselecteerd()
                    if s2 != SelAnder
                        Tmp := Act, Act := Ander, Ander := Tmp, Nieuw := s2
                }
            }
            if Nieuw = Sel {
                Log("  selectie veranderde niet na pijltjestoets")
                return false
            }
            Sel := Nieuw
            this.Wacht(Inst.Wt["SleepNavigatie"])
        }
        return Sel = Doel
    }

    static ZoekRij(t, Sleutel, Waarde, Hint) {
        Rijen := t.Rijen()
        if Hint >= 0 && Hint < Rijen && t.Cel(Hint, Sleutel) = Waarde
            return Hint
        loop Rijen
            if t.Cel(A_Index - 1, Sleutel) = Waarde
                return A_Index - 1
        return -1
    }

    ; --- Controles -------------------------------------------------------------
    ; Zoekt in het dossiervenster naar het Pat.nr (alleen het Pat.nr telt;
    ; naam + geboortedatum niet meer). Probeert het een paar seconden (het
    ; dossier kan nog laden).
    ; SCHADUWMODUS: daarnaast wordt gekeken of het Pat.nr in het Pat.nr-veld
    ; staat (Regels.DossierPatnr, "veld") en niet alleen ergens in het dossier.
    ; Dat gaat alleen naar het log ("SCHADUW Pat.nr-veld"); zodra de logs laten
    ; zien dat het in de praktijk altijd gevonden wordt, wordt dit de controle.
    static BevestigDossier(p, Hwnd) {
        if p.patnr = ""
            return false
        Patroon := "(?<!\d)\Q" p.patnr "\E(?!\d)"
        Eind := A_TickCount + 3000
        loop {
            ; Stopt met lezen zodra het Pat.nr gevonden is
            Teksten := []
            Jab.VensterTekst(Hwnd, Patroon, Teksten)
            D := Regels.DossierPatnr(Teksten, p.patnr)
            if D.los {
                Log("  dossier bevestigd (Pat.nr)")
                if !D.veld {
                    ; Misschien staat het veld verderop: dan de hele tekst lezen
                    Teksten := []
                    Jab.VensterTekst(Hwnd, "", Teksten)
                    D := Regels.DossierPatnr(Teksten, p.patnr)
                }
                Log("  SCHADUW Pat.nr-veld: " (D.veld ? "gevonden" : "NIET gevonden (Pat.nr stond elders in het dossier)"))
                return true
            }
            if A_TickCount > Eind || Ronde.Stoppen
                break
            this.Wacht(200)
        }
        Log("  dossier NIET bevestigd: Pat.nr niet gevonden (" Teksten.Length " teksten in het dossier)")
        return false
    }

    ; Kolomkoppen van alle zichtbare tabellen naar het log (geen pati"entgegevens)
    static LogZichtbareTabellen() {
        Alle := []
        Jab.ZoekTabel(this.Pid, Map(), Alle)
        Log("  Zichtbare tabellen: " Alle.Length)
        for i, t in Alle {
            Kolommen := ""
            for c, k in t.koppen
                Kolommen .= (c > 1 ? " | " : "") (k = "" ? "(leeg)" : k)
            Log("    tabel " i ": " t.rows " regels, kolommen: " Kolommen)
        }
    }

    ; --- Printen -------------------------------------------------------------
    ; Ctrl+P opent in het dossier een afdrukmenu (geen apart venster). Wacht
    ; tot het menu met het juiste item zichtbaar is, kiest het met de
    ; sneltoets die Pharmacom opgeeft, wacht tot het menu dicht is, Escape.
    ; Zet Ronde.Gekozen zodra het item gekozen is (vanaf dan telt het etiket
    ; als geprint).
    ; Dossier = het dossiervenster: alle toetsen gaan alleen daarheen.
    static PrintEtiket(Dossier) {
        Item := Inst.PrintItem
        Voor := Dossier
        if !this.Stap("^p", Inst.Wt["SleepNaCtrlP"], "Ctrl+P", Dossier)
            return false
        Gevonden := ""
        Eind := A_TickCount + Inst.Wt["MaxWachtPrint"]
        loop {
            if Ronde.Stoppen
                return Ronde.Fout("G01", "gestopt door gebruiker", false)
            Gevonden := Jab.ZoekMenuItem(this.Pid, Item)
            if Gevonden || A_TickCount > Eind
                break
            this.Wacht(30)
        }
        ; Geen menu = niet gokken: de sneltoets zou ergens anders terechtkomen
        ; en de Escape hierna zou een te laat geopend menu weer sluiten.
        if !Gevonden {
            Log("  afdrukmenu met '" Item "' verscheen niet binnen " Inst.Wt["MaxWachtPrint"] " ms")
            return Ronde.Fout("P10", "het afdrukmenu met '" Item "' verscheen niet (er is niets geprint)", false)
        }
        if !Gevonden.aan || Gevonden.toets = "" {
            Log("  '" Item "' staat uit of heeft geen sneltoets")
            return Ronde.Fout("P10", "'" Item "' kon niet gekozen worden in het afdrukmenu (er is niets geprint)", false)
        }
        Log("  afdrukmenu verschenen")
        if !WinActive("ahk_id " Voor) && !this.HaalFocusTerug(Voor)
            return Ronde.Fout("P03", "het dossier was niet meer het actieve venster", false)
        Toets := StrLower(Gevonden.toets)
        if !this.Stap("!" Toets, 0, "Alt+" StrUpper(Toets) " - " Item, Dossier)
            return false
        Ronde.Gekozen := true
        ; Wachten tot het menu dicht is (anders zou Escape het printen annuleren)
        Eind := A_TickCount + 10000
        while Jab.ZoekMenuItem(this.Pid, Item) {
            if Ronde.Stoppen
                return Ronde.Fout("G01", "gestopt door gebruiker", false)
            if A_TickCount > Eind
                return Ronde.Fout("P10", "het afdrukmenu sloot niet", false)
            this.Wacht(50)
        }
        this.Wacht(Inst.Wt["SleepNaAltB"])
        return this.Stap("{Escape}", Inst.Wt["SleepNaEscape"], "Escape", Dossier)
    }

    ; Wacht tot de medicatiehistorie weg is en de aanschrijfbuffer weer
    ; zichtbaar. Staat het dossier na 3 s nog open (Escape kwam niet aan),
    ; dan nog een Escape - alleen als het dossier het actieve venster is.
    static WachtTerug(Dossier := 0) {
        Eind := A_TickCount + Inst.Wt["MaxWachtScherm"]
        Opnieuw := A_TickCount + 3000
        loop {
            if Ronde.Stoppen
                return Ronde.Fout("G01", "gestopt door gebruiker", false)
            if Jab.ZoekTabel(this.Pid, this.HistorieKoppen) {
                if Dossier && Opnieuw && A_TickCount > Opnieuw && !WinActive("ahk_id " Dossier)
                    this.HaalFocusTerug(Dossier)
                if Dossier && Opnieuw && A_TickCount > Opnieuw && WinActive("ahk_id " Dossier) {
                    Opnieuw := 0
                    Log("  dossier nog open na 3 s")
                    if !this.Stap("{Escape}", Inst.Wt["SleepNaEscape"], "Escape opnieuw")
                        return false
                }
            } else if this.BufferBewaakt() {
                this.Wacht(Inst.Wt["SleepNaScherm"])
                return true
            }
            if A_TickCount > Eind {
                this.LogToestand("niet terug")
                return false
            }
            this.Wacht(60)
        }
    }

    ; Voor het onderzoeken van een stop: welk venster actief is en wat er van
    ; Pharmacom zichtbaar is (geen patiëntgegevens: titels via VeiligeTitel,
    ; van andere programma's alleen de programmanaam)
    static LogToestand(Wanneer) {
        a := WinExist("A")
        try Wie := !a ? "geen" : WinGetPID(a) = this.Pid ? "'" VeiligeTitel(WinGetTitle(a)) "' (Pharmacom)" : WinGetProcessName(a)
        catch
            Wie := "onbekend"
        Vensters := ""
        for h in WinGetList("ahk_pid " this.Pid)
            try Vensters .= (Vensters = "" ? "" : ", ") "'" VeiligeTitel(WinGetTitle(h)) "'" (h = this.Hwnd ? " (hoofd)" : "")
        Log("  toestand (" Wanneer "): actief venster " Wie "; vensters van Pharmacom: " Vensters
            . "; medicatiehistorie " (Jab.ZoekTabel(this.Pid, this.HistorieKoppen) ? "zichtbaar" : "weg")
            . ", aanschrijfbuffer " (this.Buffer() ? "zichtbaar" : "niet zichtbaar"))
    }

    ; Na een fout: met Escape (afdrukmenu, dossier) terug naar het hoofdvenster
    ; met de aanschrijfbuffer. Stuurt alleen toetsen als een venster van
    ; Pharmacom actief is; true als de aanschrijfbuffer weer zichtbaar is.
    static TerugNaarBuffer() {
        loop 5 {
            a := WinExist("A")
            try Apid := WinGetPID(a)
            catch
                Apid := 0
            if Apid != this.Pid && this.HaalFocusTerug()
                continue
            if Apid != this.Pid {
                Log("  terugzetten: Pharmacom is niet het actieve venster, niets gedaan")
                return false
            }
            if a = this.Hwnd {
                ok := !Jab.ZoekTabel(this.Pid, this.HistorieKoppen) && this.Buffer()
                Log(ok ? "  terugzetten: aanschrijfbuffer zichtbaar" : "  terugzetten: aanschrijfbuffer niet herkend")
                return !!ok
            }
            if A_Index = 5
                break
            MenuOpen := !!Jab.ZoekMenuItem(this.Pid, Inst.PrintItem)
            Send "{Escape}"
            Log("  terugzetten: Escape" (MenuOpen ? " (afdrukmenu)" : ""))
            ; Een afdrukmenu sluiten laat het venster open; dan volgt de
            ; volgende Escape zodra het menu weg is.
            Eind := A_TickCount + 2000
            while WinExist("A") = a && A_TickCount < Eind && !(MenuOpen && !Jab.ZoekMenuItem(this.Pid, Inst.PrintItem))
                Sleep 50
            Sleep 300
        }
        Log("  terugzetten mislukt")
        return false
    }
}

; --- Gegevens van een proces (voor KoppelingOnderzoek) ----------------------
; 32 of 64 (bitness), of 0 als het niet te bepalen is
ProcesBits(Pid) {
    if !A_Is64bitOS
        return 32
    h := DllCall("OpenProcess", "UInt", 0x1000, "Int", 0, "UInt", Pid, "Ptr")   ; PROCESS_QUERY_LIMITED_INFORMATION
    if !h
        return 0
    Wow := 0
    Ok := DllCall("IsWow64Process", "Ptr", h, "Int*", &Wow)
    DllCall("CloseHandle", "Ptr", h)
    return !Ok ? 0 : Wow ? 32 : 64
}

; Starttijd (lokale tijd, YYYYMMDDHH24MISS), of ""
ProcesStart(Pid) {
    h := DllCall("OpenProcess", "UInt", 0x1000, "Int", 0, "UInt", Pid, "Ptr")
    if !h
        return ""
    Ft := Buffer(32, 0)
    Ok := DllCall("GetProcessTimes", "Ptr", h, "Ptr", Ft, "Ptr", Ft.Ptr + 8, "Ptr", Ft.Ptr + 16, "Ptr", Ft.Ptr + 24)
    DllCall("CloseHandle", "Ptr", h)
    if !Ok
        return ""
    Lok := Buffer(8), St := Buffer(16)
    if !DllCall("FileTimeToLocalFileTime", "Ptr", Ft, "Ptr", Lok) || !DllCall("FileTimeToSystemTime", "Ptr", Lok, "Ptr", St)
        return ""
    return Format("{:04}{:02}{:02}{:02}{:02}{:02}", NumGet(St, 0, "UShort"), NumGet(St, 2, "UShort"), NumGet(St, 6, "UShort")
        , NumGet(St, 8, "UShort"), NumGet(St, 10, "UShort"), NumGet(St, 12, "UShort"))
}

; Opdrachtregel van een proces (via WMI), of ""
ProcesOpdrachtregel(Pid) {
    try for p in ComObjGet("winmgmts:").ExecQuery("SELECT CommandLine FROM Win32_Process WHERE ProcessId=" Pid)
        return String(p.CommandLine)
    return ""
}
