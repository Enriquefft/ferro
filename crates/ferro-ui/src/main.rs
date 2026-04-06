fn main() -> anyhow::Result<()> {
    tracing_subscriber::fmt()
        .with_env_filter(tracing_subscriber::EnvFilter::from_default_env())
        .init();

    tracing::info!("starting ferro");

    // TODO: init store, sync engine, UI
    println!("ferro — the inbox is a database");

    Ok(())
}
