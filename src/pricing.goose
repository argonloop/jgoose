// Model prices and context windows. OWNER: provider-cost lane. Keep signatures stable.
namespace pricing;
import std;
import src.types;

// Context window in tokens for cfg.model (0 if unknown).
fn context_window(cfg: const jc::Config&) -> i64 { return 0; }
// USD for the given token counts with cfg.model's prices (0.0 if unknown).
fn cost(cfg: const jc::Config&, input_tokens: i64, output_tokens: i64) -> f64 { return 0.0; }
