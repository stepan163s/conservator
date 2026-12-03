# Conservator

<img src="assets/logo.png" alt="Conservator logo" width="160">

An unofficial macOS companion for running Bonsai 2.5 27B locally with Dictator and Telegram. Conservator runs a local Ollama relay, disables thinking for the supported model, caps generated tokens and rejects Dictator's history-compaction requests before they reach Ollama. The relay listens on `127.0.0.1` and does not log conversation text.

Telegram can still display a compaction error when it tries to summarize its history. The rejection does not use a generation slot. The `Summary` shortcut is a separate action and still works.

## Install

1. Install and open [Ollama](https://ollama.com/download). Set up the official [Dictator](https://github.com/TelegramMessenger/Dictator) and connect it to Telegram for macOS.
2. Extract the complete Conservator folder. If the 24K Bonsai model is missing, run `./Conservator.command model` in Terminal. It uses `razoring/bonsai-2.5:27b`, downloads about 8 GB on a fresh installation and creates the local `bonsai-2.5:27b-24k` variant. It reuses existing model layers.
3. Run `./Conservator.command install` or double-click `Conservator.command`. It installs a per-user LaunchAgent. A command-line Python 3 installation at `/usr/bin/python3` is required.
4. Run `./Conservator.command connect`. In Dictator → Model, add or select an OpenAI-compatible local endpoint named **Conservator**. Use `http://127.0.0.1:11436/v1` and select `bonsai-2.5:27b-24k`. Dictator reserves provider changes for the user in its own interface. [Official setup guide](https://github.com/TelegramMessenger/Dictator/blob/main/docs/setup.md)
5. In Telegram's shortcut editor, paste the contents of `shortcuts/Draft reply.txt` or `shortcuts/Summary.txt` into **Steps** and save. These recipes each use a single model request. The optional `Draft in chat.txt` attempts to put the reply into the original chat's composer. It may replace a draft already there. Sending remains a separate user action.

If you already have a relay on port `11435`, it can stay running. Choose the new endpoint on `11436` when you want to switch.

## Use the shortcuts

| Script | What you get |
| --- | --- |
| `Draft reply.txt` | Select a message and run the shortcut to get one short reply in the assistant chat. |
| `Draft in chat.txt` | Generate a reply and ask Telegram to place it in the original chat's composer. Check the text there before pressing Send. |
| `Summary.txt` | Get up to three bullets from the most recent messages in the chat. |

Keep one instruction per line in **Steps**. Save the shortcut after pasting. If you use the optional composer script, copy any existing unsent draft before running it.

## Check and remove

- `./Conservator.command status` checks the login item, the compaction flag and whether the relay can see the model.
- `./Conservator.command test` checks that the relay rejects compaction and still generates an ordinary response. It sends a built-in test prompt to local Ollama.
- To undo the setup, first select your previous provider in Dictator → Model. Then run `./Conservator.command uninstall`. This stops the relay and removes its login item. Ollama models, Telegram shortcuts and relay logs are retained.

If Dictator cannot see the model, confirm Ollama is open and run `./Conservator.command status`. Then check that the selected provider uses port `11436`. For relay startup errors, see `~/Library/Logs/Conservator/relay.log`.

The signed apps remain in their official versions. Conservator does not require either source repository, a developer signing identity, admin access or a new VM. Release archives contain the installer, relay, shortcut recipes, artwork, this README and the license. Model weights and upstream app files are distributed separately by their respective projects.

## License and responsibility

Use Conservator at your own risk. It is provided as is, without warranty. To the extent permitted by applicable law, the authors and contributors are not responsible for damages, data loss or other problems arising from installing or using it. Review model-generated drafts before sending them.

The original Conservator code and recipes are licensed under the [MIT License](LICENSE). Conservator is independent of Telegram and Prism ML. Dictator, Telegram, Ollama and the models retain their respective terms. The underlying Bonsai model is provided by Prism ML under Apache 2.0. [Model card](https://huggingface.co/prism-ml/Ternary-Bonsai-2.5-27B-GGUF) · [Model notices](https://huggingface.co/prism-ml/Ternary-Bonsai-2.5-27B-GGUF/blob/main/NOTICE.txt)
