/// Which webserver families are installed, as the Sites Logs tab renders them.
///
/// Composition derives the flags from the Apps catalog with the existing
/// case-insensitive id match, so the modal never imports Apps wiring.
typedef SiteWebserverAvailability = ({bool nginx, bool apache, bool caddy});
