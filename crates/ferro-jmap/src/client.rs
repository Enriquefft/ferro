use async_trait::async_trait;
use ferro_core::{
    MailProvider,
    account::AccountId,
    folder::Folder,
    message::{Envelope, MessageBody, MessageId},
};

pub struct JmapProvider {
    // TODO: session, HTTP client
}

#[async_trait]
impl MailProvider for JmapProvider {
    type Error = JmapError;

    async fn list_folders(&self, _account: &AccountId) -> Result<Vec<Folder>, Self::Error> {
        todo!()
    }

    async fn fetch_envelopes(
        &self,
        _account: &AccountId,
        _folder: &str,
        _range: std::ops::Range<u32>,
    ) -> Result<Vec<Envelope>, Self::Error> {
        todo!()
    }

    async fn fetch_body(
        &self,
        _account: &AccountId,
        _id: &MessageId,
    ) -> Result<MessageBody, Self::Error> {
        todo!()
    }

    async fn move_message(
        &self,
        _account: &AccountId,
        _id: &MessageId,
        _target_folder: &str,
    ) -> Result<(), Self::Error> {
        todo!()
    }

    async fn delete_message(
        &self,
        _account: &AccountId,
        _id: &MessageId,
    ) -> Result<(), Self::Error> {
        todo!()
    }

    async fn idle(&self, _account: &AccountId, _folder: &str) -> Result<(), Self::Error> {
        todo!()
    }
}

#[derive(Debug, thiserror::Error)]
pub enum JmapError {
    #[error("HTTP error: {0}")]
    Http(#[from] reqwest::Error),
    #[error("session discovery failed")]
    SessionDiscovery,
    #[error("authentication failed")]
    Auth,
}
