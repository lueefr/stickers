# Avisos de terceiros

## Transporte nativo de figurinhas com áudio

A implementação Android de envio nativo com áudio foi portada de
[oktanon/stickers-audio](https://github.com/oktanon/stickers-audio), distribuído sob
GNU General Public License v3.0 (GPL-3.0). Os arquivos portados mantêm seus avisos de
licença e comentários de atribuição. O código original também deriva de
[lolocomotive/stickers](https://github.com/lolocomotive/stickers).

A ponte de protocolo usa a biblioteca Go
[whatsmeow](https://github.com/tulir/whatsmeow). O empacotamento Ogg/Opus e os metadados
EXIF seguem as referências e os créditos indicados no repositório
[WA-audio-stickers](https://github.com/WA-audio-stickers).

Os fontes Go e o script de compilação estão em android/wa-native/. Para compilar no
Linux com Go 1.26.x e Android NDK 29.0.14206865 instalados, execute:

    android/wa-native/build_android.sh

O script gera as bibliotecas Android para arm64-v8a, armeabi-v7a e x86_64 em
android/app/src/main/jniLibs/. Elas são artefatos locais/CI e não são versionadas.

## Importante sobre o modo nativo

O envio por whatsmeow é um transporte experimental de terceiros, não a integração
oficial de pacotes de figurinhas do WhatsApp. Ele exige vincular uma sessão como aparelho
conectado, salva os dados da sessão no armazenamento privado deste app e envia as
figurinhas diretamente ao chat do próprio usuário por padrão. O protocolo pode mudar,
deixar de funcionar ou sofrer restrições da plataforma.

A opção **Adicionar ao WhatsApp** continua separada e utiliza a integração oficial de
pacotes, incluindo o campo de áudio suportado pelo plugin. Prefira esse caminho para
pacotes convencionais instaláveis.
