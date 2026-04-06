//! Structured content extraction from standard MIME types.
//! text/calendar → CalendarEvent, multipart/report → DeliveryStatus.
//! Heuristic extraction (receipts, OTPs) is agent territory, not here.

pub struct CalendarEvent;

pub struct DeliveryStatus;
