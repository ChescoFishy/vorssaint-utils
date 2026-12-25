// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

struct MenuBarActivitiesStrings {
    let pageTitle: String
    let pageCaption: String
    let hubDescription: String
    let enableTitle: String
    let enableCaption: String
    let liquidGlassTitle: String
    let liquidGlassCaption: String
    let activitiesSectionTitle: String
    let addActivity: String
    let emptyTitle: String
    let emptyCaption: String
    let maximumReachedCaption: String
    let missingBadge: String
    let configureMenuItem: String
    let refreshNow: String
    let saveButton: String
    let cancelButton: String

    // Kind names & captions
    let kindFinderFolder: String
    let kindFinderFolderCaption: String
    let kindAIAgents: String
    let kindAIAgentsCaption: String
    let kindCalendar: String
    let kindCalendarCaption: String
    let kindTimer: String
    let kindTimerCaption: String
    let kindListeningPorts: String
    let kindListeningPortsCaption: String
    let kindWorldClock: String
    let kindWorldClockCaption: String
    let kindPeripheralBattery: String
    let kindPeripheralBatteryCaption: String
    let kindRotating: String
    let kindRotatingCaption: String

    // Editor shared
    let editorAddTitle: String
    let editorEditTitle: String
    let previewLabel: String
    let displayStyleLabel: String
    let styleIcon: String
    let styleText: String
    let styleIconAndText: String
    let labelFieldTitle: String
    let labelFieldPlaceholder: String
    let iconLabel: String
    let customSymbolPlaceholder: String
    let customSymbolUnknown: String

    // Finder folder
    let folderPathLabel: String
    let chooseFolder: String
    let sortOrderTitle: String
    let sortName: String
    let sortDateModified: String
    let sortDateCreated: String
    let foldersFirstTitle: String
    let showHiddenTitle: String
    let openInFinder: String
    let revealInFinder: String
    let emptyFolder: String
    let folderNotFound: String
    let folderPermissionDenied: String
    let folderUnreadable: String
    let moreItemsFormat: String

    // AI Agents
    let providerLabel: String
    let providerAuto: String
    let metricLabel: String
    let metricLimitAndReset: String
    let metricLimitPercent: String
    let metricResetCountdown: String
    let metricTodayCost: String
    let metricTodayTokens: String
    let windowFocusLabel: String
    let focusMostUsed: String
    let focusSession: String
    let focusWeekly: String
    let showRemainingTitle: String
    let agentsNoData: String
    let agentsSessionLabel: String
    let agentsWeeklyLabel: String
    let agentsResetsInFormat: String
    let agentsTodayFormat: String
    let agentsWorkingBadge: String
    let agentsUsedSuffix: String
    let agentsLeftSuffix: String

    // Calendar
    let calendarLeadHoursLabel: String
    let calendarMaxTitleLabel: String
    let calendarIncludeAllDayTitle: String
    let calendarNowLabel: String
    let calendarNoEvents: String
    let calendarJoinMeeting: String
    let calendarOpenApp: String
    let calendarGrantAccess: String
    let calendarPermissionNeeded: String
    let calendarAllDay: String

    // Timer / Pomodoro
    let timerPomodoroMinutesLabel: String
    let timerBreakMinutesLabel: String
    let timerPlaySoundTitle: String
    let timerIdleLabel: String
    let timerStartPomodoroFormat: String
    let timerStartBreakFormat: String
    let timerQuickCountdown: String
    let timerStartStopwatch: String
    let timerPause: String
    let timerResume: String
    let timerReset: String
    let timerStop: String
    let timerFinishedTitle: String
    let timerFocusMode: String
    let timerBreakMode: String
    let timerCountdownMode: String
    let timerStopwatchMode: String
    let timerMinutesFormat: String

    // Listening Ports
    let refreshIntervalLabel: String
    let portsFilterLabel: String
    let portsFilterPlaceholder: String
    let portsNoneListening: String
    let portsOpenInBrowser: String
    let portsCopyPort: String
    let portsCopyAddress: String
    let portsTerminateProcess: String
    let portsCountFormat: String

    // World Clock
    let worldClockTimeZoneLabel: String
    let worldClock24HourTitle: String
    let worldClockShowSecondsTitle: String
    let worldClockShowZoneCodeTitle: String
    let worldClockLocalLabel: String
    let worldClockCopyHint: String

    // Peripheral Battery
    let peripheralFilterLabel: String
    let peripheralFilterPlaceholder: String
    let peripheralNoneConnected: String

    // Rotating Activity
    let rotatingIntervalLabel: String
    let rotatingAnimationLabel: String
    let rotatingAnimSlideUp: String
    let rotatingAnimCrossfade: String
    let rotatingAnimSlideLeft: String
    let rotatingAnimNone: String
    let rotatingSkipIdleTitle: String
    let rotatingLoopItemsTitle: String
    let rotatingQuickAddTitle: String
    let rotatingEmptySlotsHint: String
    let rotatingNextItem: String
    let rotatingPause: String
    let rotatingResume: String
    let rotatingSwitchTo: String
    let rotatingShowingFormat: String
    let rotatingSummaryFormat: String
    let rotatingAddFolderSlot: String
}

extension FeatureStrings {
    static func menuBarActivities(_ language: AppLanguage) -> MenuBarActivitiesStrings {
        switch language {
        case .enUS: return .enUS
        case .es: return .es
        case .nl: return .nl
        case .ptBR: return .ptBR
        case .tr: return .tr
        case .ru: return .ru
        case .ca: return .ca
        case .sk: return .sk
        case .cs: return .cs
        case .de: return .de
        case .fr: return .fr
        case .it: return .it
        case .ja: return .ja
        case .ko: return .ko
        case .uk: return .uk
        case .zhHans: return .zhHans
        case .zhTW: return .zhTW
        case .zhHK: return .zhHK
        }
    }
}

extension MenuBarActivitiesStrings {
    static let enUS = MenuBarActivitiesStrings(
        pageTitle: "Menu Bar Activities",
        pageCaption: "Pin live status widgets and Finder folders to the menu bar, each with its own icon or label and dropdown menu.",
        hubDescription: "Pin live status widgets (AI agents, calendar, timers, ports, world clock, peripherals) and Finder folders to the menu bar",
        enableTitle: "Show activities in the menu bar",
        enableCaption: "Each enabled activity appears as its own menu bar item that you can reorder with Command-drag.",
        liquidGlassTitle: "Liquid Glass",
        liquidGlassCaption: "Use macOS Liquid Glass surfaces and translucent controls in activity menus and previews.",
        activitiesSectionTitle: "Menu bar items",
        addActivity: "Add activity",
        emptyTitle: "No activities added yet",
        emptyCaption: "Add a Finder folder or a live widget below to place it right in your menu bar.",
        maximumReachedCaption: "You can pin up to 16 activities in the menu bar.",
        missingBadge: "Missing",
        configureMenuItem: "Configure Menu Bar Activities…",
        refreshNow: "Refresh now",
        saveButton: "Save",
        cancelButton: "Cancel",
        kindFinderFolder: "Finder Folder",
        kindFinderFolderCaption: "Browse folder contents with hover submenus and Open in Finder",
        kindAIAgents: "AI Agents",
        kindAIAgentsCaption: "Track Claude, Codex, OpenCode & more usage limits and reset countdowns",
        kindCalendar: "Next Calendar Event",
        kindCalendarCaption: "Countdown to your next meeting with one-click Join Meeting",
        kindTimer: "Timer & Pomodoro",
        kindTimerCaption: "Live focus timer, quick countdowns, and stopwatch",
        kindListeningPorts: "Listening Ports",
        kindListeningPortsCaption: "Monitor local dev server ports, open localhost, or stop processes",
        kindWorldClock: "World Clock",
        kindWorldClockCaption: "Keep another time zone visible in the menu bar",
        kindPeripheralBattery: "Peripheral Battery",
        kindPeripheralBatteryCaption: "Track AirPods, keyboard, mouse, and Bluetooth battery levels",
        kindRotating: "Rotating Loop",
        kindRotatingCaption: "Cycle automatically through a custom loop of activities in one menu bar slot",
        editorAddTitle: "Add Menu Bar Activity",
        editorEditTitle: "Edit Menu Bar Activity",
        previewLabel: "Menu bar preview",
        displayStyleLabel: "Menu bar appearance",
        styleIcon: "Icon",
        styleText: "Text",
        styleIconAndText: "Icon & Text",
        labelFieldTitle: "Custom text",
        labelFieldPlaceholder: "Optional label",
        iconLabel: "Icon",
        customSymbolPlaceholder: "Custom SF Symbol name (e.g. folder.fill)",
        customSymbolUnknown: "This Mac does not have an SF Symbol with that name.",
        folderPathLabel: "Folder",
        chooseFolder: "Choose…",
        sortOrderTitle: "Sort items by",
        sortName: "Name",
        sortDateModified: "Date modified",
        sortDateCreated: "Date created",
        foldersFirstTitle: "Keep folders on top",
        showHiddenTitle: "Show hidden files",
        openInFinder: "Open in Finder",
        revealInFinder: "Reveal in Finder",
        emptyFolder: "Empty folder",
        folderNotFound: "Folder not found",
        folderPermissionDenied: "Permission needed to read folder",
        folderUnreadable: "Unable to read folder",
        moreItemsFormat: "… and %d more items",
        providerLabel: "Agent",
        providerAuto: "Auto (most active)",
        metricLabel: "Menu bar readout",
        metricLimitAndReset: "Limit % & reset",
        metricLimitPercent: "Limit %",
        metricResetCountdown: "Reset countdown",
        metricTodayCost: "Today's spend",
        metricTodayTokens: "Today's tokens",
        windowFocusLabel: "Limit window",
        focusMostUsed: "Most used",
        focusSession: "Session (5h)",
        focusWeekly: "Weekly",
        showRemainingTitle: "Show remaining % instead of used %",
        agentsNoData: "No agent activity recorded yet",
        agentsSessionLabel: "Session",
        agentsWeeklyLabel: "Weekly",
        agentsResetsInFormat: "resets in %@",
        agentsTodayFormat: "Today: %@ tokens · %@",
        agentsWorkingBadge: "Active",
        agentsUsedSuffix: "used",
        agentsLeftSuffix: "left",
        calendarLeadHoursLabel: "Look ahead",
        calendarMaxTitleLabel: "Max title length",
        calendarIncludeAllDayTitle: "Include all-day events",
        calendarNowLabel: "Now",
        calendarNoEvents: "No upcoming events",
        calendarJoinMeeting: "Join Meeting",
        calendarOpenApp: "Open Calendar",
        calendarGrantAccess: "Grant Calendar Access…",
        calendarPermissionNeeded: "Calendar access needed",
        calendarAllDay: "All day",
        timerPomodoroMinutesLabel: "Focus duration (min)",
        timerBreakMinutesLabel: "Break duration (min)",
        timerPlaySoundTitle: "Play sound when timer finishes",
        timerIdleLabel: "Timer",
        timerStartPomodoroFormat: "Start Focus (%d min)",
        timerStartBreakFormat: "Start Break (%d min)",
        timerQuickCountdown: "Quick Countdown",
        timerStartStopwatch: "Start Stopwatch",
        timerPause: "Pause",
        timerResume: "Resume",
        timerReset: "Reset",
        timerStop: "Stop",
        timerFinishedTitle: "Done",
        timerFocusMode: "Focus",
        timerBreakMode: "Break",
        timerCountdownMode: "Countdown",
        timerStopwatchMode: "Stopwatch",
        timerMinutesFormat: "%d min",
        refreshIntervalLabel: "Refresh interval",
        portsFilterLabel: "Filter ports (optional)",
        portsFilterPlaceholder: "e.g. 3000, 5173, 8080 (empty = all)",
        portsNoneListening: "No listening ports",
        portsOpenInBrowser: "Open in Browser",
        portsCopyPort: "Copy Port",
        portsCopyAddress: "Copy Address",
        portsTerminateProcess: "Terminate Process",
        portsCountFormat: "%d ports",
        worldClockTimeZoneLabel: "Time zone",
        worldClock24HourTitle: "Use 24-hour clock",
        worldClockShowSecondsTitle: "Show seconds",
        worldClockShowZoneCodeTitle: "Show zone label",
        worldClockLocalLabel: "Local",
        worldClockCopyHint: "Click any clock to copy",
        peripheralFilterLabel: "Device filter (optional)",
        peripheralFilterPlaceholder: "e.g. AirPods (empty = lowest battery)",
        peripheralNoneConnected: "No battery peripherals detected",
        rotatingIntervalLabel: "Rotate every",
        rotatingAnimationLabel: "Switch animation",
        rotatingAnimSlideUp: "Slide up",
        rotatingAnimCrossfade: "Crossfade",
        rotatingAnimSlideLeft: "Slide left",
        rotatingAnimNone: "None",
        rotatingSkipIdleTitle: "Skip idle or empty widgets",
        rotatingLoopItemsTitle: "Activities in loop",
        rotatingQuickAddTitle: "Add to loop",
        rotatingEmptySlotsHint: "Select at least one activity to rotate through.",
        rotatingNextItem: "Next in Loop",
        rotatingPause: "Pause Rotation",
        rotatingResume: "Resume Rotation",
        rotatingSwitchTo: "Switch to",
        rotatingShowingFormat: "Showing %1$d of %2$d · %3$@",
        rotatingSummaryFormat: "%1$d items · every %2$ds",
        rotatingAddFolderSlot: "Add Folder…"
    )

    static let es = MenuBarActivitiesStrings(
        pageTitle: "Actividades en la barra de menús",
        pageCaption: "Fija widgets de estado en vivo y carpetas de Finder en la barra de menús, cada uno con su icono o texto y menú desplegable.",
        hubDescription: "Fija widgets en vivo (agentes de IA, calendario, temporizador, puertos, reloj mundial, periféricos) y carpetas de Finder en la barra de menús",
        enableTitle: "Mostrar actividades en la barra de menús",
        enableCaption: "Cada actividad activada aparece como un ítem propio que puedes reordenar arrastrando con ⌘.",
        liquidGlassTitle: "Liquid Glass",
        liquidGlassCaption: "Usa superficies Liquid Glass y controles translúcidos de macOS en los menús y vistas previas.",
        activitiesSectionTitle: "Elementos en la barra de menús",
        addActivity: "Agregar actividad",
        emptyTitle: "Todavía no hay actividades",
        emptyCaption: "Agrega una carpeta de Finder o un widget en vivo abajo para colocarlo en tu barra de menús.",
        maximumReachedCaption: "Puedes fijar hasta 16 actividades en la barra de menús.",
        missingBadge: "No encontrada",
        configureMenuItem: "Configurar actividades en la barra de menús…",
        refreshNow: "Actualizar ahora",
        saveButton: "Guardar",
        cancelButton: "Cancelar",
        kindFinderFolder: "Carpeta de Finder",
        kindFinderFolderCaption: "Explora carpetas con submenús desplegables al pasar el mouse y Abrir en Finder",
        kindAIAgents: "Agentes de IA",
        kindAIAgentsCaption: "Uso de Claude, Codex, OpenCode y cuenta regresiva hasta el reset",
        kindCalendar: "Próximo evento",
        kindCalendarCaption: "Cuenta regresiva para tu próxima reunión con acceso rápido para unirte",
        kindTimer: "Temporizador y Pomodoro",
        kindTimerCaption: "Temporizador de enfoque en vivo, cuentas regresivas y cronómetro",
        kindListeningPorts: "Puertos activos",
        kindListeningPortsCaption: "Monitorea puertos locales de desarrollo, abre localhost o detiene procesos",
        kindWorldClock: "Reloj mundial",
        kindWorldClockCaption: "Muestra otra zona horaria siempre visible en la barra de menús",
        kindPeripheralBattery: "Batería de periféricos",
        kindPeripheralBatteryCaption: "Muestra la batería de AirPods, teclado, mouse y dispositivos Bluetooth",
        kindRotating: "Actividad rotativa",
        kindRotatingCaption: "Alterna automáticamente entre varios widgets en un solo espacio de la barra",
        editorAddTitle: "Agregar actividad a la barra de menús",
        editorEditTitle: "Editar actividad de la barra de menús",
        previewLabel: "Vista previa en la barra de menús",
        displayStyleLabel: "Apariencia en la barra de menús",
        styleIcon: "Icono",
        styleText: "Texto",
        styleIconAndText: "Icono y texto",
        labelFieldTitle: "Texto personalizado",
        labelFieldPlaceholder: "Etiqueta opcional",
        iconLabel: "Icono",
        customSymbolPlaceholder: "Nombre de SF Symbol (ej. folder.fill)",
        customSymbolUnknown: "Esta Mac no tiene un SF Symbol con ese nombre.",
        folderPathLabel: "Carpeta",
        chooseFolder: "Elegir…",
        sortOrderTitle: "Ordenar elementos por",
        sortName: "Nombre",
        sortDateModified: "Fecha de modificación",
        sortDateCreated: "Fecha de creación",
        foldersFirstTitle: "Mostrar carpetas primero",
        showHiddenTitle: "Mostrar archivos ocultos",
        openInFinder: "Abrir en Finder",
        revealInFinder: "Mostrar en Finder",
        emptyFolder: "Carpeta vacía",
        folderNotFound: "Carpeta no encontrada",
        folderPermissionDenied: "Se necesita permiso para leer la carpeta",
        folderUnreadable: "No se pudo leer la carpeta",
        moreItemsFormat: "… y %d elementos más",
        providerLabel: "Agente",
        providerAuto: "Automático (más activo)",
        metricLabel: "Indicador en la barra",
        metricLimitAndReset: "% de límite y reset",
        metricLimitPercent: "% de límite",
        metricResetCountdown: "Tiempo hasta el reset",
        metricTodayCost: "Gasto de hoy",
        metricTodayTokens: "Tokens de hoy",
        windowFocusLabel: "Ventana de límite",
        focusMostUsed: "Más usada",
        focusSession: "Sesión (5 h)",
        focusWeekly: "Semanal",
        showRemainingTitle: "Mostrar % restante en lugar de % usado",
        agentsNoData: "Aún no hay actividad de agentes registrada",
        agentsSessionLabel: "Sesión",
        agentsWeeklyLabel: "Semanal",
        agentsResetsInFormat: "se reinicia en %@",
        agentsTodayFormat: "Hoy: %@ tokens · %@",
        agentsWorkingBadge: "Activo",
        agentsUsedSuffix: "usado",
        agentsLeftSuffix: "restante",
        calendarLeadHoursLabel: "Anticipación",
        calendarMaxTitleLabel: "Longitud máxima del título",
        calendarIncludeAllDayTitle: "Incluir eventos de todo el día",
        calendarNowLabel: "Ahora",
        calendarNoEvents: "Sin eventos próximos",
        calendarJoinMeeting: "Unirse a la reunión",
        calendarOpenApp: "Abrir Calendario",
        calendarGrantAccess: "Permitir acceso al Calendario…",
        calendarPermissionNeeded: "Se requiere acceso al Calendario",
        calendarAllDay: "Todo el día",
        timerPomodoroMinutesLabel: "Duración de enfoque (min)",
        timerBreakMinutesLabel: "Duración de descanso (min)",
        timerPlaySoundTitle: "Reproducir sonido al terminar",
        timerIdleLabel: "Temporizador",
        timerStartPomodoroFormat: "Iniciar enfoque (%d min)",
        timerStartBreakFormat: "Iniciar descanso (%d min)",
        timerQuickCountdown: "Cuenta regresiva rápida",
        timerStartStopwatch: "Iniciar cronómetro",
        timerPause: "Pausar",
        timerResume: "Reanudar",
        timerReset: "Reiniciar",
        timerStop: "Detener",
        timerFinishedTitle: "Listo",
        timerFocusMode: "Enfoque",
        timerBreakMode: "Descanso",
        timerCountdownMode: "Temporizador",
        timerStopwatchMode: "Cronómetro",
        timerMinutesFormat: "%d min",
        refreshIntervalLabel: "Intervalo de actualización",
        portsFilterLabel: "Filtrar puertos (opcional)",
        portsFilterPlaceholder: "ej. 3000, 5173, 8080 (vacío = todos)",
        portsNoneListening: "Sin puertos escuchando",
        portsOpenInBrowser: "Abrir en el navegador",
        portsCopyPort: "Copiar puerto",
        portsCopyAddress: "Copiar dirección",
        portsTerminateProcess: "Finalizar proceso",
        portsCountFormat: "%d puertos",
        worldClockTimeZoneLabel: "Zona horaria",
        worldClock24HourTitle: "Formato de 24 horas",
        worldClockShowSecondsTitle: "Mostrar segundos",
        worldClockShowZoneCodeTitle: "Mostrar etiqueta de zona",
        worldClockLocalLabel: "Local",
        worldClockCopyHint: "Haz clic en un reloj para copiar",
        peripheralFilterLabel: "Filtrar dispositivo (opcional)",
        peripheralFilterPlaceholder: "ej. AirPods (vacío = menor batería)",
        peripheralNoneConnected: "No se detectaron periféricos con batería",
        rotatingIntervalLabel: "Rotar cada",
        rotatingAnimationLabel: "Animación de cambio",
        rotatingAnimSlideUp: "Deslizar arriba",
        rotatingAnimCrossfade: "Fundido",
        rotatingAnimSlideLeft: "Deslizar izquierda",
        rotatingAnimNone: "Sin animación",
        rotatingSkipIdleTitle: "Omitir widgets inactivos o vacíos",
        rotatingLoopItemsTitle: "Actividades en el bucle",
        rotatingQuickAddTitle: "Agregar al bucle",
        rotatingEmptySlotsHint: "Selecciona al menos una actividad para rotar.",
        rotatingNextItem: "Siguiente en el bucle",
        rotatingPause: "Pausar rotación",
        rotatingResume: "Reanudar rotación",
        rotatingSwitchTo: "Cambiar a",
        rotatingShowingFormat: "Mostrando %1$d de %2$d · %3$@",
        rotatingSummaryFormat: "%1$d ítems · cada %2$ds",
        rotatingAddFolderSlot: "Agregar carpeta…"
    )

    static let nl = enUS.localized(
        pageTitle: "Menubalkactiviteiten",
        hubDescription: "Zet live widgets (AI-agents, agenda, timer, poorten, wereldklok, randapparatuur) en Finder-mappen vast in de menubalk",
        enableTitle: "Activiteiten in de menubalk tonen",
        addActivity: "Activiteit toevoegen",
        configureMenuItem: "Configureer menubalkactiviteiten…",
        refreshNow: "Nu vernieuwen",
        saveButton: "Bewaar",
        cancelButton: "Annuleer",
        openInFinder: "Open in Finder",
        revealInFinder: "Toon in Finder"
    )

    static let ptBR = enUS.localized(
        pageTitle: "Atividades na barra de menus",
        hubDescription: "Fixe widgets ao vivo (agentes de IA, calendário, timer, portas, relógio mundial, periféricos) e pastas do Finder na barra de menus",
        enableTitle: "Mostrar atividades na barra de menus",
        addActivity: "Adicionar atividade",
        configureMenuItem: "Configurar atividades na barra de menus…",
        refreshNow: "Atualizar agora",
        saveButton: "Salvar",
        cancelButton: "Cancelar",
        openInFinder: "Abrir no Finder",
        revealInFinder: "Mostrar no Finder"
    )

    static let tr = enUS.localized(
        pageTitle: "Menü Çubuğu Etkinlikleri",
        hubDescription: "Canlı araç takımlarını (yapay zeka ajanları, takvim, zamanlayıcı, portlar, dünya saati, çevre birimleri) ve Finder klasörlerini menü çubuğuna sabitleyin",
        enableTitle: "Etkinlikleri menü çubuğunda göster",
        addActivity: "Etkinlik ekle",
        configureMenuItem: "Menü Çubuğu Etkinliklerini Ayarla…",
        refreshNow: "Şimdi yenile",
        saveButton: "Kaydet",
        cancelButton: "Vazgeç",
        openInFinder: "Finder’da Aç",
        revealInFinder: "Finder’da Göster"
    )

    static let ru = enUS.localized(
        pageTitle: "Активности в строке меню",
        hubDescription: "Закрепляйте живые виджеты (ИИ-агенты, календарь, таймер, порты, мировые часы, периферия) и папки Finder в строке меню",
        enableTitle: "Показывать активности в строке меню",
        addActivity: "Добавить активность",
        configureMenuItem: "Настроить активности в строке меню…",
        refreshNow: "Обновить сейчас",
        saveButton: "Сохранить",
        cancelButton: "Отмена",
        openInFinder: "Открыть в Finder",
        revealInFinder: "Показать в Finder"
    )

    static let ca = enUS.localized(
        pageTitle: "Activitats a la barra de menús",
        hubDescription: "Fixa ginys en directe (agents d’IA, calendari, temporitzador, ports, rellotge mundial, perifèrics) i carpetes del Finder a la barra de menús",
        enableTitle: "Mostra les activitats a la barra de menús",
        addActivity: "Afegeix activitat",
        configureMenuItem: "Configura les activitats a la barra de menús…",
        refreshNow: "Actualitza ara",
        saveButton: "Desa",
        cancelButton: "Cancel·la",
        openInFinder: "Obre al Finder",
        revealInFinder: "Mostra al Finder"
    )

    static let sk = enUS.localized(
        pageTitle: "Aktivity v lište menu",
        hubDescription: "Pripnite živé widgety (AI agenti, kalendár, časovač, porty, svetový čas, periférie) a priečinky Findera do lišty menu",
        enableTitle: "Zobraziť aktivity v lište menu",
        addActivity: "Pridať aktivitu",
        configureMenuItem: "Nastaviť aktivity v lište menu…",
        refreshNow: "Obnoviť teraz",
        saveButton: "Uložiť",
        cancelButton: "Zrušiť",
        openInFinder: "Otvoriť vo Finderi",
        revealInFinder: "Zobraziť vo Finderi"
    )

    static let cs = enUS.localized(
        pageTitle: "Aktivity v řádku nabídek",
        hubDescription: "Připněte živé widgety (AI agenti, kalendář, časovač, porty, světový čas, periferie) a složky Finderu do řádku nabídek",
        enableTitle: "Zobrazit aktivity v řádku nabídek",
        addActivity: "Přidat aktivitu",
        configureMenuItem: "Nastavit aktivity v řádku nabídek…",
        refreshNow: "Obnovit nyní",
        saveButton: "Uložit",
        cancelButton: "Zrušit",
        openInFinder: "Otevřít ve Finderu",
        revealInFinder: "Zobrazit ve Finderu"
    )

    static let de = enUS.localized(
        pageTitle: "Menüleisten-Aktivitäten",
        hubDescription: "Hefte Live-Widgets (KI-Agenten, Kalender, Timer, Ports, Weltuhr, Peripherie) und Finder-Ordner an die Menüleiste",
        enableTitle: "Aktivitäten in der Menüleiste anzeigen",
        addActivity: "Aktivität hinzufügen",
        configureMenuItem: "Menüleisten-Aktivitäten konfigurieren…",
        refreshNow: "Jetzt aktualisieren",
        saveButton: "Sichern",
        cancelButton: "Abbrechen",
        openInFinder: "Im Finder öffnen",
        revealInFinder: "Im Finder zeigen"
    )

    static let fr = enUS.localized(
        pageTitle: "Activités de la barre des menus",
        hubDescription: "Épinglez des widgets en direct (agents IA, calendrier, minuteur, ports, horloge mondiale, périphériques) et des dossiers Finder dans la barre des menus",
        enableTitle: "Afficher les activités dans la barre des menus",
        addActivity: "Ajouter une activité",
        configureMenuItem: "Configurer les activités de la barre des menus…",
        refreshNow: "Actualiser maintenant",
        saveButton: "Enregistrer",
        cancelButton: "Annuler",
        openInFinder: "Ouvrir dans le Finder",
        revealInFinder: "Afficher dans le Finder"
    )

    static let it = enUS.localized(
        pageTitle: "Attività nella barra dei menu",
        hubDescription: "Fissa widget live (agenti IA, calendario, timer, porte, orologio mondiale, periferiche) e cartelle del Finder nella barra dei menu",
        enableTitle: "Mostra le attività nella barra dei menu",
        addActivity: "Aggiungi attività",
        configureMenuItem: "Configura attività nella barra dei menu…",
        refreshNow: "Aggiorna ora",
        saveButton: "Salva",
        cancelButton: "Annulla",
        openInFinder: "Apri nel Finder",
        revealInFinder: "Mostra nel Finder"
    )

    static let ja = enUS.localized(
        pageTitle: "メニューバーアクティビティ",
        hubDescription: "ライブウィジェット（AIエージェント、カレンダー、タイマー、ポート、世界時計、周辺機器）やFinderフォルダをメニューバーにピン留め",
        enableTitle: "メニューバーにアクティビティを表示",
        addActivity: "アクティビティを追加",
        configureMenuItem: "メニューバーアクティビティを設定…",
        refreshNow: "今すぐ更新",
        saveButton: "保存",
        cancelButton: "キャンセル",
        openInFinder: "Finderで開く",
        revealInFinder: "Finderで表示"
    )

    static let ko = enUS.localized(
        pageTitle: "메뉴 막대 활동",
        hubDescription: "실시간 위젯(AI 에이전트, 캘린더, 타이머, 포트, 세계 시계, 주변 기기) 및 Finder 폴더를 메뉴 막대에 고정",
        enableTitle: "메뉴 막대에 활동 표시",
        addActivity: "활동 추가",
        configureMenuItem: "메뉴 막대 활동 설정…",
        refreshNow: "지금 새로 고침",
        saveButton: "저장",
        cancelButton: "취소",
        openInFinder: "Finder에서 열기",
        revealInFinder: "Finder에서 보기"
    )

    static let uk = enUS.localized(
        pageTitle: "Активності в рядку меню",
        hubDescription: "Закріплюйте живі віджети (ШІ-агенти, календар, таймер, порти, світовий час, периферія) та папки Finder у рядку меню",
        enableTitle: "Показувати активності в рядку меню",
        addActivity: "Додати активність",
        configureMenuItem: "Налаштувати активності в рядку меню…",
        refreshNow: "Оновити зараз",
        saveButton: "Зберегти",
        cancelButton: "Скасувати",
        openInFinder: "Відкрити у Finder",
        revealInFinder: "Показати у Finder"
    )

    static let zhHans = enUS.localized(
        pageTitle: "菜单栏活动",
        hubDescription: "将实时小组件（AI 代理、日历、计时器、端口、世界时钟、外设电量）和访达文件夹固定到菜单栏",
        enableTitle: "在菜单栏中显示活动",
        addActivity: "添加活动",
        configureMenuItem: "配置菜单栏活动…",
        refreshNow: "立即刷新",
        saveButton: "保存",
        cancelButton: "取消",
        openInFinder: "在访达中打开",
        revealInFinder: "在访达中显示"
    )

    static let zhTW = enUS.localized(
        pageTitle: "選單列活動",
        hubDescription: "將即時小工具（AI 代理、行事曆、計時器、連接埠、世界時鐘、周邊電量）與 Finder 資料夾釘選到選單列",
        enableTitle: "在選單列顯示活動",
        addActivity: "加入活動",
        configureMenuItem: "設定選單列活動…",
        refreshNow: "立即重新整理",
        saveButton: "儲存",
        cancelButton: "取消",
        openInFinder: "在 Finder 中打開",
        revealInFinder: "在 Finder 中顯示"
    )

    static let zhHK = enUS.localized(
        pageTitle: "選單列活動",
        hubDescription: "將即時小工具（AI 代理、日曆、計時器、連接埠、世界時鐘、周邊電量）與 Finder 資料夾釘選到選單列",
        enableTitle: "在選單列顯示活動",
        addActivity: "加入活動",
        configureMenuItem: "設定選單列活動…",
        refreshNow: "立即重新整理",
        saveButton: "儲存",
        cancelButton: "取消",
        openInFinder: "在 Finder 中開啟",
        revealInFinder: "在 Finder 中顯示"
    )

    private func localized(pageTitle: String,
                           hubDescription: String,
                           enableTitle: String,
                           addActivity: String,
                           configureMenuItem: String,
                           refreshNow: String,
                           saveButton: String,
                           cancelButton: String,
                           openInFinder: String,
                           revealInFinder: String) -> MenuBarActivitiesStrings {
        MenuBarActivitiesStrings(
            pageTitle: pageTitle,
            pageCaption: pageCaption,
            hubDescription: hubDescription,
            enableTitle: enableTitle,
            enableCaption: enableCaption,
            liquidGlassTitle: liquidGlassTitle,
            liquidGlassCaption: liquidGlassCaption,
            activitiesSectionTitle: activitiesSectionTitle,
            addActivity: addActivity,
            emptyTitle: emptyTitle,
            emptyCaption: emptyCaption,
            maximumReachedCaption: maximumReachedCaption,
            missingBadge: missingBadge,
            configureMenuItem: configureMenuItem,
            refreshNow: refreshNow,
            saveButton: saveButton,
            cancelButton: cancelButton,
            kindFinderFolder: kindFinderFolder,
            kindFinderFolderCaption: kindFinderFolderCaption,
            kindAIAgents: kindAIAgents,
            kindAIAgentsCaption: kindAIAgentsCaption,
            kindCalendar: kindCalendar,
            kindCalendarCaption: kindCalendarCaption,
            kindTimer: kindTimer,
            kindTimerCaption: kindTimerCaption,
            kindListeningPorts: kindListeningPorts,
            kindListeningPortsCaption: kindListeningPortsCaption,
            kindWorldClock: kindWorldClock,
            kindWorldClockCaption: kindWorldClockCaption,
            kindPeripheralBattery: kindPeripheralBattery,
            kindPeripheralBatteryCaption: kindPeripheralBatteryCaption,
            kindRotating: kindRotating,
            kindRotatingCaption: kindRotatingCaption,
            editorAddTitle: editorAddTitle,
            editorEditTitle: editorEditTitle,
            previewLabel: previewLabel,
            displayStyleLabel: displayStyleLabel,
            styleIcon: styleIcon,
            styleText: styleText,
            styleIconAndText: styleIconAndText,
            labelFieldTitle: labelFieldTitle,
            labelFieldPlaceholder: labelFieldPlaceholder,
            iconLabel: iconLabel,
            customSymbolPlaceholder: customSymbolPlaceholder,
            customSymbolUnknown: customSymbolUnknown,
            folderPathLabel: folderPathLabel,
            chooseFolder: chooseFolder,
            sortOrderTitle: sortOrderTitle,
            sortName: sortName,
            sortDateModified: sortDateModified,
            sortDateCreated: sortDateCreated,
            foldersFirstTitle: foldersFirstTitle,
            showHiddenTitle: showHiddenTitle,
            openInFinder: openInFinder,
            revealInFinder: revealInFinder,
            emptyFolder: emptyFolder,
            folderNotFound: folderNotFound,
            folderPermissionDenied: folderPermissionDenied,
            folderUnreadable: folderUnreadable,
            moreItemsFormat: moreItemsFormat,
            providerLabel: providerLabel,
            providerAuto: providerAuto,
            metricLabel: metricLabel,
            metricLimitAndReset: metricLimitAndReset,
            metricLimitPercent: metricLimitPercent,
            metricResetCountdown: metricResetCountdown,
            metricTodayCost: metricTodayCost,
            metricTodayTokens: metricTodayTokens,
            windowFocusLabel: windowFocusLabel,
            focusMostUsed: focusMostUsed,
            focusSession: focusSession,
            focusWeekly: focusWeekly,
            showRemainingTitle: showRemainingTitle,
            agentsNoData: agentsNoData,
            agentsSessionLabel: agentsSessionLabel,
            agentsWeeklyLabel: agentsWeeklyLabel,
            agentsResetsInFormat: agentsResetsInFormat,
            agentsTodayFormat: agentsTodayFormat,
            agentsWorkingBadge: agentsWorkingBadge,
            agentsUsedSuffix: agentsUsedSuffix,
            agentsLeftSuffix: agentsLeftSuffix,
            calendarLeadHoursLabel: calendarLeadHoursLabel,
            calendarMaxTitleLabel: calendarMaxTitleLabel,
            calendarIncludeAllDayTitle: calendarIncludeAllDayTitle,
            calendarNowLabel: calendarNowLabel,
            calendarNoEvents: calendarNoEvents,
            calendarJoinMeeting: calendarJoinMeeting,
            calendarOpenApp: calendarOpenApp,
            calendarGrantAccess: calendarGrantAccess,
            calendarPermissionNeeded: calendarPermissionNeeded,
            calendarAllDay: calendarAllDay,
            timerPomodoroMinutesLabel: timerPomodoroMinutesLabel,
            timerBreakMinutesLabel: timerBreakMinutesLabel,
            timerPlaySoundTitle: timerPlaySoundTitle,
            timerIdleLabel: timerIdleLabel,
            timerStartPomodoroFormat: timerStartPomodoroFormat,
            timerStartBreakFormat: timerStartBreakFormat,
            timerQuickCountdown: timerQuickCountdown,
            timerStartStopwatch: timerStartStopwatch,
            timerPause: timerPause,
            timerResume: timerResume,
            timerReset: timerReset,
            timerStop: timerStop,
            timerFinishedTitle: timerFinishedTitle,
            timerFocusMode: timerFocusMode,
            timerBreakMode: timerBreakMode,
            timerCountdownMode: timerCountdownMode,
            timerStopwatchMode: timerStopwatchMode,
            timerMinutesFormat: timerMinutesFormat,
            refreshIntervalLabel: refreshIntervalLabel,
            portsFilterLabel: portsFilterLabel,
            portsFilterPlaceholder: portsFilterPlaceholder,
            portsNoneListening: portsNoneListening,
            portsOpenInBrowser: portsOpenInBrowser,
            portsCopyPort: portsCopyPort,
            portsCopyAddress: portsCopyAddress,
            portsTerminateProcess: portsTerminateProcess,
            portsCountFormat: portsCountFormat,
            worldClockTimeZoneLabel: worldClockTimeZoneLabel,
            worldClock24HourTitle: worldClock24HourTitle,
            worldClockShowSecondsTitle: worldClockShowSecondsTitle,
            worldClockShowZoneCodeTitle: worldClockShowZoneCodeTitle,
            worldClockLocalLabel: worldClockLocalLabel,
            worldClockCopyHint: worldClockCopyHint,
            peripheralFilterLabel: peripheralFilterLabel,
            peripheralFilterPlaceholder: peripheralFilterPlaceholder,
            peripheralNoneConnected: peripheralNoneConnected,
            rotatingIntervalLabel: rotatingIntervalLabel,
            rotatingAnimationLabel: rotatingAnimationLabel,
            rotatingAnimSlideUp: rotatingAnimSlideUp,
            rotatingAnimCrossfade: rotatingAnimCrossfade,
            rotatingAnimSlideLeft: rotatingAnimSlideLeft,
            rotatingAnimNone: rotatingAnimNone,
            rotatingSkipIdleTitle: rotatingSkipIdleTitle,
            rotatingLoopItemsTitle: rotatingLoopItemsTitle,
            rotatingQuickAddTitle: rotatingQuickAddTitle,
            rotatingEmptySlotsHint: rotatingEmptySlotsHint,
            rotatingNextItem: rotatingNextItem,
            rotatingPause: rotatingPause,
            rotatingResume: rotatingResume,
            rotatingSwitchTo: rotatingSwitchTo,
            rotatingShowingFormat: rotatingShowingFormat,
            rotatingSummaryFormat: rotatingSummaryFormat,
            rotatingAddFolderSlot: rotatingAddFolderSlot
        )
    }
}
