# Avisos de terceiros

## Integração oficial de pacotes do WhatsApp

A integração Android de pacotes utiliza o exemplo oficial
[WhatsApp/stickers](https://github.com/WhatsApp/stickers), sob a licença BSD indicada
no diretório `vendor/whatsapp_stickers_plus/LICENSE`. O fluxo de áudio usa o contrato
documentado pelo próprio WhatsApp: a coluna `sticker_sound_file_name` no
`ContentProvider` e o arquivo servido pela rota `stickers_asset`.

O app não usa pareamento de aparelhos, protocolo privado, `whatsmeow` nem envio
direto de mensagens. O usuário adiciona o pack pela ação oficial
`com.whatsapp.intent.action.ENABLE_STICKER_PACK`.
