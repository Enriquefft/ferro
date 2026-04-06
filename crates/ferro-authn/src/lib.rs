//! Inbound email authentication: DKIM signature verification, SPF checking, DMARC alignment.

pub struct AuthResult {
    pub dkim: AuthStatus,
    pub spf: AuthStatus,
    pub dmarc: AuthStatus,
}

pub enum AuthStatus {
    Pass,
    Fail,
    None,
}
