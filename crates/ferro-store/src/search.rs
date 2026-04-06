use std::path::Path;
use tantivy::schema::{Schema, STORED, TEXT};
use tantivy::{Index, IndexWriter};

pub struct SearchIndex {
    index: Index,
    writer: IndexWriter,
}

impl SearchIndex {
    pub fn open(path: &Path) -> Result<Self, SearchError> {
        let mut schema_builder = Schema::builder();
        schema_builder.add_text_field("message_id", STORED);
        schema_builder.add_text_field("account_id", STORED);
        schema_builder.add_text_field("subject", TEXT | STORED);
        schema_builder.add_text_field("from", TEXT | STORED);
        schema_builder.add_text_field("body", TEXT);
        let schema = schema_builder.build();

        std::fs::create_dir_all(path)?;
        let index = Index::create_in_dir(path, schema)?;
        let writer = index.writer(50_000_000)?; // 50MB heap

        Ok(Self { index, writer })
    }
}

#[derive(Debug, thiserror::Error)]
pub enum SearchError {
    #[error("tantivy error: {0}")]
    Tantivy(#[from] tantivy::TantivyError),
    #[error("io error: {0}")]
    Io(#[from] std::io::Error),
}
