use async_trait::async_trait;

use crate::account::AccountId;
use crate::folder::Folder;
use crate::message::{Envelope, MessageBody, MessageId};

/// Unified trait bridging JMAP and IMAP backends.
#[async_trait]
pub trait MailProvider: Send + Sync {
    type Error: std::error::Error + Send + Sync + 'static;

    async fn list_folders(&self, account: &AccountId) -> Result<Vec<Folder>, Self::Error>;

    async fn fetch_envelopes(
        &self,
        account: &AccountId,
        folder: &str,
        range: std::ops::Range<u32>,
    ) -> Result<Vec<Envelope>, Self::Error>;

    async fn fetch_body(
        &self,
        account: &AccountId,
        id: &MessageId,
    ) -> Result<MessageBody, Self::Error>;

    async fn move_message(
        &self,
        account: &AccountId,
        id: &MessageId,
        target_folder: &str,
    ) -> Result<(), Self::Error>;

    async fn delete_message(
        &self,
        account: &AccountId,
        id: &MessageId,
    ) -> Result<(), Self::Error>;

    async fn idle(&self, account: &AccountId, folder: &str) -> Result<(), Self::Error>;
}
