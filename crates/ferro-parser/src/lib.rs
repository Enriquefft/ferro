use bytes::Bytes;

/// A parsed MIME message tree.
#[derive(Debug, Clone)]
pub struct MimeTree {
    pub headers: Vec<Header>,
    pub body: MimeBody,
}

/// A parsed header field — references into the source buffer where possible.
#[derive(Debug, Clone)]
pub struct Header {
    pub name: String,
    pub value: String,
}

/// The body of a MIME part.
#[derive(Debug, Clone)]
pub enum MimeBody {
    Text(String),
    Html(Bytes),
    Multipart {
        subtype: String,
        parts: Vec<MimePart>,
    },
}

/// A single MIME part within a multipart message.
#[derive(Debug, Clone)]
pub struct MimePart {
    pub headers: Vec<Header>,
    pub body: MimeBody,
}

/// Convenience view over a parsed message.
#[derive(Debug, Clone)]
pub struct MimeMessage {
    pub subject: String,
    pub text_body: Option<String>,
    pub html_body: Option<Bytes>,
    pub attachments: Vec<AttachmentInfo>,
}

#[derive(Debug, Clone)]
pub struct AttachmentInfo {
    pub filename: Option<String>,
    pub mime_type: String,
    pub size: usize,
}

/// Parse raw MIME bytes into a structured tree.
pub fn parse_mime(_raw: &[u8]) -> Result<MimeMessage, ParseError> {
    // TODO: implement winnow-based MIME parser
    //  - zero-copy header slicing (&[u8] into input buffer)
    //  - multipart walking, nested message/rfc822
    //  - Base64/QP decoding, charset conversion
    //  - security limits: 64 nesting depth, 998 header line, 1MB header block, 50MB body
    todo!()
}

/// Parse into the full MIME tree representation.
pub fn parse_tree(_raw: &[u8]) -> Result<MimeTree, ParseError> {
    todo!()
}

#[derive(Debug, thiserror::Error)]
pub enum ParseError {
    #[error("invalid MIME structure")]
    InvalidStructure,
    #[error("nesting depth exceeded (max 64)")]
    NestingTooDeep,
    #[error("header too long (max 998 chars)")]
    HeaderTooLong,
    #[error("header block too large (max 1MB)")]
    HeaderBlockTooLarge,
    #[error("body part too large (max 50MB)")]
    BodyTooLarge,
    #[error("unsupported charset: {0}")]
    UnsupportedCharset(String),
    #[error("malformed encoding")]
    MalformedEncoding,
}
