#!/usr/bin/env python3
"""Import Moonfin's existing translations for matching native SwiftUI literals."""

import argparse
import json
from pathlib import Path
import re


ROOT = Path(__file__).resolve().parents[2]
CATALOG = ROOT / "native-apple" / "Resources" / "Localizable.xcstrings"
LITERALS = re.compile(
    r'\b(?:Text|Label|Button|Toggle|Tab|Picker|Section|Link|TextField|ContentUnavailableView|'
    r'LocalizedStringResource|LocalizedStringKey|navigationTitle|alert|confirmationDialog|accessibilityLabel|accessibilityHint)\s*'
    r'\(\s*(?:title:\s*)?("(?:[^"\\\r\n]|\\.)*")'
)
TRANSLATION_KEYS = {
    "Request More": "requestMore",
    "Request More in 4K": "requestMore4k",
    "Movie Details": "calendarMovieDetails",
    "Details Sections": "detailSections",
    "Directors and Writers": "detailSectionCrew",
    "Treat Book Folders as Series": "bookFoldersAsSeries",
    "Playback Information": "playbackInformation",
    "Player Buttons": "osdButtons",
    "Cast & Crew": "castAndCrew",
    "Playback Speed": "playerTooltipPlaybackSpeed",
    "Lock Landscape": "playerTooltipLockLandscape",
    "Allow Rotation": "playerTooltipUnlockOrientation",
    "Allow Clickpad Seeking": "clickpadSeeking",
    "When Left, Right and touchpad swipes can seek. Otherwise the first one brings up the controls.": "clickpadSeekingDescription",
    "When controls are showing": "clickpadSeekingControlsVisible",
    "Only while paused": "clickpadSeekingPausedOnly",
    "App Banner": "topShelfAppBanner",
    "Select Version": "selectVersion",
    "Apple TV Home Screen": "appleTvHomeScreen",
    "Latest Media": "topShelfLatestMedia",
    "Secondary Subtitles": "secondarySubtitleTrack",
    "Subtitle Download Languages": "subtitleDownloadLanguages",
    "Languages to search when downloading subtitles, up to 5. Auto searches one language picked from your default subtitle language or the video.": "subtitleDownloadLanguagesDescription",
    "Subtitle Track": "subtitleTrack",
    "Embedded": "embedded",
    "Internal": "internal",
    "Preferred Secondary Subtitle Language": "preferredSecondarySubtitleLanguage",
    "Playlist Order": "spotlightPlaylistOrder",
    "Playlist Sort Options": "playlistSortOptions",
    "Server Order": "sortServerOrder",
    "Alphabetical": "sortAlphabetical",
    "Release Order (Ascending)": "sortReleaseAscending",
    "Release Order (Descending)": "sortReleaseDescending",
    "Add Server Folder": "adminAddPath",
    "Add Folder": "add",
    "Refresh Folders": "refresh",
    "Remove Folder": "adminRemovePath",
    "Remove Server Folder": "adminRemovePath",
    "No server folders configured": "adminNoMediaPaths",
    "Library Metadata": "adminMetadataSettings",
    "Metadata Downloaders": "adminLibraryTabDownloaders",
    "Create Group": "chatCreate",
    "New Group": "chatNewGroup",
    "Start Fresh": "startOver",
    "Group Info": "chatGroupInfo",
    "Group Name": "chatGroupName",
    "Add People": "chatAddMember",
    "Remove from Group": "chatRemoveMember",
    "Watch Channel Live": "watchChannelLive",
    "Leave Group": "chatLeave",
    "View Photo": "chatViewPhoto",
    "Send Photo": "chatAttach",
    "Edit Message": "edit",
    "Edited": "chatEdited",
    "Delete Message": "delete",
    "Clear Conversation": "chatClear",
    "Play next unwatched": "savedMediaPlayNextUnwatched",
    "Mark Watched": "contextMenuMarkWatched",
    "Mark Unwatched": "contextMenuMarkUnwatched",
    "Go to Series": "contextMenuGoToSeries",
    "Add to Favorites": "contextMenuAddToFavorites",
    "Remove from Favorites": "contextMenuRemoveFromFavorites",
    "View Details": "trackActionViewDetails",
    "Playback Info": "playbackInformation",
    "Channel": "playbackInfoChannel",
    "Program": "playbackInfoProgram",
    "Media Segment Countdown": "settingsMediaSegmentCountdown",
    "Auto Hide Skip Button": "settingsSkipButtonAutoHide",
    "Automatically dismiss the skip intro and outro button after a few seconds.": "settingsSkipButtonAutoHideDescription",
    "Progress Bar": "settingsProgressBar",
    "Timer": "settingsTimer",
    "Both": "settingsBoth",
    "Zoom Mode": "playerZoomMode",
    "Zoom to Fill": "autoCrop",
    "Hide Media Description": "hideHomeMediaDescription",
    "Hide Watch Progress": "hideHomeWatchProgress",
    "Hide Unwatched Count": "hideHomeUnwatchedCount",
}
# These pinned Home translations name a different screen. Fall back to the development language
# until each translation is corrected upstream.
WRONG_CONTEXT_TRANSLATIONS = {
    "Hide Media Description": {
        "Hide Media Description on Details Page",
        "Medienbeschreibung auf der Detailseite ausblenden",
        "Verberg de mediabeschrijving op de detailpagina",
        "Ascunde descrierea media din pagina de detalii",
        "在详情页隐藏媒体描述",
    },
}
NATIVE_TRANSLATIONS = {
    "Book Authors Unavailable": {
        "de": "Buchautoren nicht verfügbar",
        "es": "Autores de libros no disponibles",
        "fr": "Auteurs de livres indisponibles",
        "it": "Autori dei libri non disponibili",
        "ja": "本の著者を表示できません",
    },
    "Loading Book Authors": {
        "de": "Buchautoren werden geladen",
        "es": "Cargando autores de libros",
        "fr": "Chargement des auteurs de livres",
        "it": "Caricamento degli autori dei libri",
        "ja": "本の著者を読み込み中",
    },
    "No Authors": {
        "de": "Keine Autoren",
        "es": "No hay autores",
        "fr": "Aucun auteur",
        "it": "Nessun autore",
        "ja": "著者はいません",
    },
    "Verify Cancellation": {
        "de": "Stornierung prüfen",
        "es": "Verificar cancelación",
        "fr": "Vérifier l’annulation",
        "it": "Verifica l’annullamento",
        "ja": "キャンセルを確認",
    },
    "Verify 4K Cancellation": {
        "de": "4K-Stornierung prüfen",
        "es": "Verificar cancelación en 4K",
        "fr": "Vérifier l’annulation 4K",
        "it": "Verifica l’annullamento in 4K",
        "ja": "4Kのキャンセルを確認",
    },
    "This request has changed. Review the current details.": {
        "de": "Diese Anfrage hat sich geändert. Prüfe die aktuellen Details.",
        "es": "Esta solicitud ha cambiado. Revisa los detalles actuales.",
        "fr": "Cette demande a changé. Consulte les détails actuels.",
        "it": "Questa richiesta è cambiata. Controlla i dettagli attuali.",
        "ja": "このリクエストは変更されました。現在の詳細を確認してください。",
    },
    "The cancellation could not be confirmed. Review the current details.": {
        "de": "Die Stornierung konnte nicht bestätigt werden. Prüfe die aktuellen Details.",
        "es": "No se pudo confirmar la cancelación. Revisa los detalles actuales.",
        "fr": "L’annulation n’a pas pu être confirmée. Consulte les détails actuels.",
        "it": "Non è stato possibile confermare l’annullamento. Controlla i dettagli attuali.",
        "ja": "キャンセルを確認できませんでした。現在の詳細を確認してください。",
    },
    "Verify Request": {
        "de": "Anfrage prüfen",
        "es": "Verificar solicitud",
        "fr": "Vérifier la demande",
        "it": "Verifica la richiesta",
        "ja": "リクエストを確認",
    },
    "Couldn’t Verify Request": {
        "de": "Anfrage konnte nicht bestätigt werden",
        "es": "No se pudo verificar la solicitud",
        "fr": "Impossible de vérifier la demande",
        "it": "Impossibile verificare la richiesta",
        "ja": "リクエストを確認できませんでした",
    },
    "Movie Details Unavailable": {
        "de": "Filmdetails nicht verfügbar",
        "es": "Detalles de la película no disponibles",
        "fr": "Détails du film indisponibles",
        "it": "Dettagli del film non disponibili",
        "ja": "映画の詳細を表示できません",
    },
    "Verify Watchlist": {
        "de": "Merkliste prüfen",
        "es": "Comprobar lista de seguimiento",
        "fr": "Vérifier la liste de suivi",
        "it": "Verifica la lista da guardare",
        "ja": "ウォッチリストを確認",
    },
    "Issue Reported": {
        "de": "Problem gemeldet",
        "es": "Problema notificado",
        "fr": "Problème signalé",
        "it": "Problema segnalato",
        "ja": "問題を報告しました",
    },
    "Issue Reporting Unavailable": {
        "de": "Problemmeldung nicht verfügbar",
        "es": "No se puede notificar el problema",
        "fr": "Signalement indisponible",
        "it": "Segnalazione non disponibile",
        "ja": "問題を報告できません",
    },
    "Issue Receipt Unavailable": {
        "de": "Bestätigung der Meldung nicht verfügbar",
        "es": "No se pudo confirmar el informe",
        "fr": "Confirmation du signalement indisponible",
        "it": "Conferma della segnalazione non disponibile",
        "ja": "報告の受領を確認できません",
    },
    "Missing Collection Movies": {
        "de": "Fehlende Filme der Sammlung",
        "es": "Películas que faltan en la colección",
        "fr": "Films manquants dans la collection",
        "it": "Film mancanti nella collezione",
        "ja": "コレクションにない映画",
    },
    "All Settings": {
        "de": "Alle Einstellungen",
        "es": "Todos los ajustes",
        "fr": "Tous les réglages",
        "it": "Tutte le impostazioni",
        "ja": "すべての設定",
    },
    "Category": {
        "de": "Kategorie",
        "es": "Categoría",
        "fr": "Catégorie",
        "it": "Categoria",
        "ja": "カテゴリ",
    },
    "Review and Publish Calendar Filters": {
        "de": "Kalenderfilter prüfen und veröffentlichen",
        "es": "Revisar y publicar filtros del calendario",
        "fr": "Vérifier et publier les filtres du calendrier",
        "it": "Rivedi e pubblica i filtri del calendario",
        "ja": "カレンダーフィルターを確認して公開",
    },
    "Verify Calendar Publish": {
        "de": "Veröffentlichung der Kalendereinstellungen prüfen",
        "es": "Verificar la publicación de los ajustes del calendario",
        "fr": "Vérifier la publication des réglages du calendrier",
        "it": "Verifica la pubblicazione delle impostazioni del calendario",
        "ja": "カレンダー設定の公開を確認",
    },
    "Publish Calendar Filters": {
        "de": "Kalenderfilter veröffentlichen",
        "es": "Publicar filtros del calendario",
        "fr": "Publier les filtres du calendrier",
        "it": "Pubblica i filtri del calendario",
        "ja": "カレンダーフィルターを公開",
    },
    "Calendar Filters Already Up to Date": {
        "de": "Kalenderfilter sind bereits aktuell",
        "es": "Los filtros del calendario ya están actualizados",
        "fr": "Les filtres du calendrier sont déjà à jour",
        "it": "I filtri del calendario sono già aggiornati",
        "ja": "カレンダーフィルターは最新です",
    },
    "Calendar Filters Published": {
        "de": "Kalenderfilter veröffentlicht",
        "es": "Filtros del calendario publicados",
        "fr": "Filtres du calendrier publiés",
        "it": "Filtri del calendario pubblicati",
        "ja": "カレンダーフィルターを公開しました",
    },
    "Calendar Filters Could Not Be Published": {
        "de": "Kalenderfilter konnten nicht veröffentlicht werden",
        "es": "No se pudieron publicar los filtros del calendario",
        "fr": "Impossible de publier les filtres du calendrier",
        "it": "Impossibile pubblicare i filtri del calendario",
        "ja": "カレンダーフィルターを公開できませんでした",
    },
    "Calendar Publish Needs Verification": {
        "de": "Veröffentlichung der Kalendereinstellungen muss geprüft werden",
        "es": "Hay que verificar la publicación de los ajustes del calendario",
        "fr": "La publication des réglages du calendrier doit être vérifiée",
        "it": "La pubblicazione delle impostazioni del calendario richiede una verifica",
        "ja": "カレンダー設定の公開を確認してください",
    },
    "Saved Calendar Filters Differ. Review Again.": {
        "de": "Gespeicherte Kalenderfilter weichen ab. Erneut prüfen.",
        "es": "Los filtros guardados son distintos. Revísalos de nuevo.",
        "fr": "Les filtres enregistrés diffèrent. Vérifiez-les à nouveau.",
        "it": "I filtri salvati sono diversi. Controllali di nuovo.",
        "ja": "保存済みのカレンダーフィルターが異なります。もう一度確認してください。",
    },
    "Import Calendar Filters from Moonbase": {
        "de": "Kalenderfilter aus Moonbase importieren",
        "es": "Importar filtros del calendario desde Moonbase",
        "fr": "Importer les filtres du calendrier depuis Moonbase",
        "it": "Importa i filtri del calendario da Moonbase",
        "ja": "Moonbaseからカレンダーフィルターをインポート",
    },
    "Calendar Filters Imported": {
        "de": "Kalenderfilter importiert",
        "es": "Filtros del calendario importados",
        "fr": "Filtres du calendrier importés",
        "it": "Filtri del calendario importati",
        "ja": "カレンダーフィルターをインポートしました",
    },
    "No Saved Calendar Filters": {
        "de": "Keine gespeicherten Kalenderfilter",
        "es": "No hay filtros del calendario guardados",
        "fr": "Aucun filtre du calendrier enregistré",
        "it": "Nessun filtro del calendario salvato",
        "ja": "保存済みのカレンダーフィルターがありません",
    },
    "Calendar Filters Could Not Be Imported": {
        "de": "Kalenderfilter konnten nicht importiert werden",
        "es": "No se pudieron importar los filtros del calendario",
        "fr": "Impossible d’importer les filtres du calendrier",
        "it": "Impossibile importare i filtri del calendario",
        "ja": "カレンダーフィルターをインポートできませんでした",
    },
    "Import Calendar Appearance and Actions from Moonbase": {
        "de": "Kalenderdarstellung und Aktionen aus Moonbase importieren",
        "es": "Importar la apariencia y las acciones del calendario desde Moonbase",
        "fr": "Importer l’apparence et les actions du calendrier depuis Moonbase",
    },
    "Review and Publish Calendar Appearance and Actions": {
        "de": "Kalenderdarstellung und Aktionen prüfen und veröffentlichen",
        "es": "Revisar y publicar la apariencia y las acciones del calendario",
        "fr": "Vérifier et publier l’apparence et les actions du calendrier",
    },
    "Publish Calendar Appearance and Actions": {
        "de": "Kalenderdarstellung und Aktionen veröffentlichen",
        "es": "Publicar la apariencia y las acciones del calendario",
        "fr": "Publier l’apparence et les actions du calendrier",
    },
    "Calendar Appearance and Actions Imported": {
        "de": "Kalenderdarstellung und Aktionen importiert",
        "es": "Apariencia y acciones del calendario importadas",
        "fr": "Apparence et actions du calendrier importées",
    },
    "No Saved Calendar Appearance or Actions": {
        "de": "Keine Kalenderdarstellung oder Aktionen gespeichert",
        "es": "No hay ajustes guardados de apariencia ni de acciones del calendario",
        "fr": "Aucun réglage d’apparence ou d’action du calendrier enregistré",
    },
    "Calendar Appearance and Actions Could Not Be Imported": {
        "de": "Kalenderdarstellung und Aktionen konnten nicht importiert werden",
        "es": "No se pudo importar la apariencia y las acciones del calendario",
        "fr": "Impossible d’importer l’apparence et les actions du calendrier",
    },
    "Calendar Appearance and Actions Already Up to Date": {
        "de": "Kalenderdarstellung und Aktionen sind bereits aktuell",
        "es": "La apariencia y las acciones del calendario ya están actualizadas",
        "fr": "L’apparence et les actions du calendrier sont déjà à jour",
    },
    "Calendar Appearance and Actions Published": {
        "de": "Kalenderdarstellung und Aktionen veröffentlicht",
        "es": "Apariencia y acciones del calendario publicadas",
        "fr": "Apparence et actions du calendrier publiées",
    },
    "Calendar Appearance and Actions Could Not Be Published": {
        "de": "Kalenderdarstellung und Aktionen konnten nicht veröffentlicht werden",
        "es": "No se pudo publicar la apariencia y las acciones del calendario",
        "fr": "Impossible de publier l’apparence et les actions du calendrier",
    },
    "Saved Calendar Appearance and Actions Differ. Review Again.": {
        "de": "Die gespeicherte Kalenderdarstellung und die Aktionen weichen ab. Erneut prüfen.",
        "es": "La apariencia y las acciones guardadas del calendario son distintas. Revísalas de nuevo.",
        "fr": "L’apparence et les actions enregistrées diffèrent. Vérifiez-les à nouveau.",
    },
    "Upcoming Releases Sync": {
        "de": "Sync für kommende Veröffentlichungen",
        "es": "Sincronizar próximos estrenos",
        "fr": "Synchronisation des prochaines sorties",
    },
    "Import Upcoming Releases Settings from Moonbase": {
        "de": "Einstellungen für kommende Veröffentlichungen aus Moonbase importieren",
        "es": "Importar ajustes de próximos estrenos desde Moonbase",
        "fr": "Importer les réglages des prochaines sorties depuis Moonbase",
    },
    "Review and Publish Upcoming Releases Settings": {
        "de": "Einstellungen für kommende Veröffentlichungen prüfen und veröffentlichen",
        "es": "Revisar y publicar ajustes de próximos estrenos",
        "fr": "Vérifier et publier les réglages des prochaines sorties",
    },
    "Publish Upcoming Releases Settings": {
        "de": "Einstellungen für kommende Veröffentlichungen veröffentlichen",
        "es": "Publicar ajustes de próximos estrenos",
        "fr": "Publier les réglages des prochaines sorties",
    },
    "Upcoming Releases Settings Imported": {
        "de": "Einstellungen für kommende Veröffentlichungen importiert",
        "es": "Ajustes de próximos estrenos importados",
        "fr": "Réglages des prochaines sorties importés",
    },
    "No Saved Upcoming Releases Settings": {
        "de": "Keine Einstellungen für kommende Veröffentlichungen gespeichert",
        "es": "No hay ajustes guardados de próximos estrenos",
        "fr": "Aucun réglage des prochaines sorties enregistré",
    },
    "Upcoming Releases Settings Could Not Be Imported": {
        "de": "Einstellungen für kommende Veröffentlichungen konnten nicht importiert werden",
        "es": "No se pudieron importar los ajustes de próximos estrenos",
        "fr": "Impossible d’importer les réglages des prochaines sorties",
    },
    "Upcoming Releases Settings Already Up to Date": {
        "de": "Einstellungen für kommende Veröffentlichungen sind bereits aktuell",
        "es": "Los ajustes de próximos estrenos ya están actualizados",
        "fr": "Les réglages des prochaines sorties sont déjà à jour",
    },
    "Upcoming Releases Settings Published": {
        "de": "Einstellungen für kommende Veröffentlichungen veröffentlicht",
        "es": "Ajustes de próximos estrenos publicados",
        "fr": "Réglages des prochaines sorties publiés",
    },
    "Upcoming Releases Settings Could Not Be Published": {
        "de": "Einstellungen für kommende Veröffentlichungen konnten nicht veröffentlicht werden",
        "es": "No se pudieron publicar los ajustes de próximos estrenos",
        "fr": "Impossible de publier les réglages des prochaines sorties",
    },
    "Saved Upcoming Releases Settings Differ. Review Again.": {
        "de": "Gespeicherte Einstellungen für kommende Veröffentlichungen weichen ab. Erneut prüfen.",
        "es": "Los ajustes guardados de próximos estrenos son distintos. Revísalos de nuevo.",
        "fr": "Les réglages enregistrés des prochaines sorties diffèrent. Vérifiez-les à nouveau.",
    },
    "Upcoming Releases Merge": {
        "de": "Kommende Veröffentlichungen zusammenführen",
        "es": "Combinar próximos estrenos",
        "fr": "Fusion des prochaines sorties",
    },
    "Import Upcoming Releases Merge from Moonbase": {
        "de": "Zusammenführung kommender Veröffentlichungen aus Moonbase importieren",
        "es": "Importar la combinación de próximos estrenos desde Moonbase",
        "fr": "Importer la fusion des prochaines sorties depuis Moonbase",
    },
    "Review and Publish Upcoming Releases Merge": {
        "de": "Zusammenführung kommender Veröffentlichungen prüfen und veröffentlichen",
        "es": "Revisar y publicar la combinación de próximos estrenos",
        "fr": "Vérifier et publier la fusion des prochaines sorties",
    },
    "Publish Upcoming Releases Merge": {
        "de": "Zusammenführung kommender Veröffentlichungen veröffentlichen",
        "es": "Publicar la combinación de próximos estrenos",
        "fr": "Publier la fusion des prochaines sorties",
    },
    "Upcoming Releases Merge Imported": {
        "de": "Zusammenführung kommender Veröffentlichungen importiert",
        "es": "Combinación de próximos estrenos importada",
        "fr": "Fusion des prochaines sorties importée",
    },
    "No Saved Upcoming Releases Merge Setting": {
        "de": "Keine Einstellung für die Zusammenführung kommender Veröffentlichungen gespeichert",
        "es": "No hay un ajuste guardado para combinar próximos estrenos",
        "fr": "Aucun réglage de fusion des prochaines sorties enregistré",
    },
    "Upcoming Releases Merge Could Not Be Imported": {
        "de": "Zusammenführung kommender Veröffentlichungen konnte nicht importiert werden",
        "es": "No se pudo importar la combinación de próximos estrenos",
        "fr": "Impossible d’importer la fusion des prochaines sorties",
    },
    "Upcoming Releases Merge Already Up to Date": {
        "de": "Zusammenführung kommender Veröffentlichungen ist bereits aktuell",
        "es": "La combinación de próximos estrenos ya está actualizada",
        "fr": "La fusion des prochaines sorties est déjà à jour",
    },
    "Upcoming Releases Merge Published": {
        "de": "Zusammenführung kommender Veröffentlichungen veröffentlicht",
        "es": "Combinación de próximos estrenos publicada",
        "fr": "Fusion des prochaines sorties publiée",
    },
    "Upcoming Releases Merge Could Not Be Published": {
        "de": "Zusammenführung kommender Veröffentlichungen konnte nicht veröffentlicht werden",
        "es": "No se pudo publicar la combinación de próximos estrenos",
        "fr": "Impossible de publier la fusion des prochaines sorties",
    },
    "Saved Upcoming Releases Merge Differs. Review Again.": {
        "de": "Die gespeicherte Zusammenführung kommender Veröffentlichungen weicht ab. Erneut prüfen.",
        "es": "La combinación guardada de próximos estrenos es distinta. Revísala de nuevo.",
        "fr": "La fusion enregistrée des prochaines sorties diffère. Vérifiez-la à nouveau.",
    },
    "End of track": {
        "de": "Am Titelende",
        "es": "Al terminar la pista",
        "fr": "À la fin du morceau",
        "it": "Alla fine del brano",
        "ja": "曲の終了時",
    },
    "Release Playback Unavailable": {
        "de": "Wiedergabe dieser Veröffentlichung nicht verfügbar",
        "es": "No se puede reproducir este estreno",
        "fr": "Lecture de cette sortie indisponible",
    },
    "Request Unavailable": {
        "de": "Anfrage nicht verfügbar",
        "es": "Solicitud no disponible",
        "fr": "Demande indisponible",
    },
    "Upcoming Home Rows Sync": {
        "de": "Startseitenzeilen für kommende Veröffentlichungen synchronisieren",
        "es": "Sincronizar las filas de próximos estrenos en Inicio",
        "fr": "Synchroniser les rangées des prochaines sorties sur l’accueil",
    },
    "Import Upcoming Home Rows from Moonbase": {
        "de": "Startseitenzeilen für kommende Veröffentlichungen aus Moonbase importieren",
        "es": "Importar las filas de próximos estrenos desde Moonbase",
        "fr": "Importer les rangées des prochaines sorties depuis Moonbase",
    },
    "Review and Publish Upcoming Home Rows": {
        "de": "Startseitenzeilen für kommende Veröffentlichungen prüfen und veröffentlichen",
        "es": "Revisar y publicar las filas de próximos estrenos",
        "fr": "Vérifier et publier les rangées des prochaines sorties",
    },
    "Publish Upcoming Home Rows": {
        "de": "Startseitenzeilen für kommende Veröffentlichungen veröffentlichen",
        "es": "Publicar las filas de próximos estrenos",
        "fr": "Publier les rangées des prochaines sorties",
    },
    "Upcoming Home Rows Imported": {
        "de": "Startseitenzeilen für kommende Veröffentlichungen importiert",
        "es": "Filas de próximos estrenos importadas",
        "fr": "Rangées des prochaines sorties importées",
    },
    "No Saved Upcoming Home Rows": {
        "de": "Keine Startseitenzeilen für kommende Veröffentlichungen gespeichert",
        "es": "No hay filas de próximos estrenos guardadas",
        "fr": "Aucune rangée des prochaines sorties enregistrée",
    },
    "Upcoming Home Rows Could Not Be Imported": {
        "de": "Startseitenzeilen für kommende Veröffentlichungen konnten nicht importiert werden",
        "es": "No se pudieron importar las filas de próximos estrenos",
        "fr": "Impossible d’importer les rangées des prochaines sorties",
    },
    "Upcoming Home Rows Already Up to Date": {
        "de": "Startseitenzeilen für kommende Veröffentlichungen sind bereits aktuell",
        "es": "Las filas de próximos estrenos ya están actualizadas",
        "fr": "Les rangées des prochaines sorties sont déjà à jour",
    },
    "Upcoming Home Rows Published": {
        "de": "Startseitenzeilen für kommende Veröffentlichungen veröffentlicht",
        "es": "Filas de próximos estrenos publicadas",
        "fr": "Rangées des prochaines sorties publiées",
    },
    "Upcoming Home Rows Could Not Be Published": {
        "de": "Startseitenzeilen für kommende Veröffentlichungen konnten nicht veröffentlicht werden",
        "es": "No se pudieron publicar las filas de próximos estrenos",
        "fr": "Impossible de publier les rangées des prochaines sorties",
    },
    "Saved Upcoming Home Rows Differ. Review Again.": {
        "de": "Gespeicherte Startseitenzeilen für kommende Veröffentlichungen weichen ab. Erneut prüfen.",
        "es": "Las filas guardadas de próximos estrenos son distintas. Revísalas de nuevo.",
        "fr": "Les rangées enregistrées des prochaines sorties diffèrent. Vérifiez-les à nouveau.",
    },
    "Upcoming TV Shows": {
        "de": "Kommende Serien",
        "es": "Próximas series",
        "fr": "Séries à venir",
    },
    "Use Previous Calendar Views on This Device": {
        "de": "Frühere Kalenderansichten auf diesem Gerät verwenden",
        "es": "Usar las vistas anteriores del calendario de este dispositivo",
        "fr": "Utiliser les anciennes vues du calendrier sur cet appareil",
    },
    "Calendar Views Sync": {
        "de": "Kalenderansichten synchronisieren",
        "es": "Sincronizar vistas del calendario",
        "fr": "Synchroniser les vues du calendrier",
    },
    "Import Calendar View Settings from Moonbase": {
        "de": "Kalenderansichten aus Moonbase importieren",
        "es": "Importar las vistas del calendario desde Moonbase",
        "fr": "Importer les vues du calendrier depuis Moonbase",
    },
    "Review and Publish Calendar View Settings": {
        "de": "Kalenderansichten prüfen und veröffentlichen",
        "es": "Revisar y publicar las vistas del calendario",
        "fr": "Vérifier et publier les vues du calendrier",
    },
    "Publish Calendar View Settings": {
        "de": "Kalenderansichten veröffentlichen",
        "es": "Publicar las vistas del calendario",
        "fr": "Publier les vues du calendrier",
    },
    "Calendar View Settings Imported": {
        "de": "Kalenderansichten importiert",
        "es": "Vistas del calendario importadas",
        "fr": "Vues du calendrier importées",
    },
    "No Saved Calendar View Settings": {
        "de": "Keine Kalenderansichten gespeichert",
        "es": "No hay vistas del calendario guardadas",
        "fr": "Aucune vue du calendrier enregistrée",
    },
    "Calendar View Settings Could Not Be Imported": {
        "de": "Kalenderansichten konnten nicht importiert werden",
        "es": "No se pudieron importar las vistas del calendario",
        "fr": "Impossible d’importer les vues du calendrier",
    },
    "Calendar View Settings Already Up to Date": {
        "de": "Kalenderansichten sind bereits aktuell",
        "es": "Las vistas del calendario ya están actualizadas",
        "fr": "Les vues du calendrier sont déjà à jour",
    },
    "Calendar View Settings Published": {
        "de": "Kalenderansichten veröffentlicht",
        "es": "Vistas del calendario publicadas",
        "fr": "Vues du calendrier publiées",
    },
    "Calendar View Settings Could Not Be Published": {
        "de": "Kalenderansichten konnten nicht veröffentlicht werden",
        "es": "No se pudieron publicar las vistas del calendario",
        "fr": "Impossible de publier les vues du calendrier",
    },
    "Saved Calendar View Settings Differ. Review Again.": {
        "de": "Gespeicherte Kalenderansichten weichen ab. Erneut prüfen.",
        "es": "Las vistas guardadas del calendario son distintas. Revísalas de nuevo.",
        "fr": "Les vues du calendrier enregistrées diffèrent. Vérifiez-les à nouveau.",
    },
    "Play Queue from Server": {
        "de": "Warteschlange vom Server wiedergeben",
        "es": "Reproducir la cola desde el servidor",
        "fr": "Lire la file d’attente depuis le serveur",
        "it": "Riproduci la coda dal server",
        "ja": "キューをサーバーから再生",
    },
}
INTERPOLATED_TRANSLATION_KEYS = {
    "Version %@": ("versionNumber", "{number}"),
    "Failed to play %@": ("failedToPlayChannel", "{name}"),
    "%@ days": ("adminLibRefreshDays", "{days}"),
    "Every %@ seconds": ("adminLibThumbnailEverySeconds", "{count}"),
    "%@s": ("secondsValue", "{value}"),
    "Ends at %@": ("endsAt", "{time}"),
    "Ends in %@": ("endsIn", "{time}"),
    "Watching %@": ("friendsWatching", "{title}"),
    "Last watched %@": ("friendsLastWatched", "{title}"),
    "Last seen %@": ("friendsLastSeen", "{time}"),
    "%@ wants to be friends": ("friendsRequestFrom", "{name}"),
    "Request sent to %@": ("friendsRequestSent", "{name}"),
    "Open %@": ("friendsOpenItem", "{title}"),
    "Requested by %@": ("requestedByName", "{name}"),
    "Season %@": ("seasonNumber", "{number}"),
    "%@ (Guest Star)": ("guestStarWithRole", "{role}"),
    "%@ (Episode Director)": ("episodeDirectorWithRole", "{role}"),
    "%@ (Episode Writer)": ("episodeWriterWithRole", "{role}"),
    "Remove %@ from %@?": ("removeFromPlaylistConfirm", ("{item}", "{playlist}")),
    "Delete %@": ("savedMediaDeleteSeason", "{season}"),
    "You finished %@. Delete its download to free up space, or keep it and stop asking.":
        ("deleteFinishedDownloadMessage", "{title}"),
    "You: %@": ("chatYouSaid", "{text}"),
    "Take back the request you sent to %@?": ("friendsCancelRequestBody", "{name}"),
    "Remove %@ from your friends? You can add them again later.": ("friendsRemoveBody", "{name}"),
}


def native_keys():
    keys = set()
    for path in sorted((ROOT / "native-apple" / "Sources").rglob("*.swift")):
        source = path.read_text(encoding="utf-8")
        # An explicitly translated label can also return from a computed LocalizedStringKey.
        keys.update(value for value in NATIVE_TRANSLATIONS if json.dumps(value, ensure_ascii=False) in source)
        for literal in LITERALS.findall(source):
            try:
                value = json.loads(literal)
            except json.JSONDecodeError:
                continue
            if value and not re.search(r"[{}]", value):
                keys.add(value)
    return keys


def normalized(text):
    return "".join(character.lower() for character in text if character.isalnum())


def locale_identifier(flutter):
    aliases = {"zh": "zh-Hans", "zh_CN": "zh-Hans-CN", "zh_TW": "zh-Hant-TW", "zh_HK": "zh-Hant-HK",
               "yue_CN": "yue-Hans-CN", "yue_HK": "yue-Hant-HK"}
    return aliases.get(flutter, flutter.replace("_", "-"))


def format_translation(value, text):
    if not isinstance(text, str) or not text.strip():
        return None
    if text in WRONG_CONTEXT_TRANSLATIONS.get(value, ()):
        return None
    if value in INTERPOLATED_TRANSLATION_KEYS:
        _, placeholders = INTERPOLATED_TRANSLATION_KEYS[value]
        if isinstance(placeholders, str):
            placeholders = (placeholders,)
        for position, placeholder in enumerate(placeholders, start=1):
            if text.count(placeholder) != 1:
                return None
            specifier = "%@" if len(placeholders) == 1 else f"%{position}$@"
            text = text.replace(placeholder, specifier)
    return None if re.search(r"[{}]", text) else text


def build_catalog():
    sources = ROOT / "lib" / "l10n"
    english = json.loads((sources / "app_en.arb").read_text(encoding="utf-8"))
    keys = native_keys()
    candidates = {}
    for key, value in english.items():
        if not key.startswith("@") and isinstance(value, str) and value in keys:
            candidates.setdefault(value, []).append(key)
    primary = {}
    for value, matches in candidates.items():
        comparable = normalized(value)
        primary[value] = min(matches, key=lambda key: (normalized(key) != comparable, len(key), key))
    primary.update({value: key for value, key in TRANSLATION_KEYS.items() if value in keys and key in english})
    primary.update({value: key for value, (key, _) in INTERPOLATED_TRANSLATION_KEYS.items() if key in english})

    strings = {value: {"extractionState": "manual", "localizations": {}} for value in primary}
    languages = set()
    for path in sorted(sources.glob("app_*.arb")):
        locale = locale_identifier(path.stem.removeprefix("app_"))
        if locale == "en":
            continue
        translated = json.loads(path.read_text(encoding="utf-8"))
        for value, key in primary.items():
            text = format_translation(value, translated.get(key))
            if text is None:
                continue
            strings[value]["localizations"][locale] = {"stringUnit": {"state": "translated", "value": text}}
            languages.add(locale)

    for value, translations in NATIVE_TRANSLATIONS.items():
        if value in keys:
            strings[value] = {
                "extractionState": "manual",
                "localizations": {
                    locale: {"stringUnit": {"state": "translated", "value": text}}
                    for locale, text in translations.items()
                },
            }
            languages.update(translations)

    published = {key: entry for key, entry in strings.items() if entry["localizations"]}
    return {"sourceLanguage": "en", "strings": published, "version": "1.0"}, len(languages)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Verify that the checked-in string catalog is current.")
    args = parser.parse_args()
    catalog, languages = build_catalog()
    serialized = json.dumps(catalog, ensure_ascii=False, indent=2, sort_keys=True) + "\n"
    if args.check:
        if not CATALOG.is_file() or CATALOG.read_text(encoding="utf-8") != serialized:
            parser.exit(1, "The native string catalog differs from the Flutter translations and SwiftUI keys.\n")
    else:
        CATALOG.write_text(serialized, encoding="utf-8")
    print(f"{len(catalog['strings'])} native interface strings across {languages} locale catalogs")


if __name__ == "__main__":
    main()
