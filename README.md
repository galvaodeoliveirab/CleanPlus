![Clean+: limpe, atualize e cuide do seu Mac em um só lugar](docs/capa.png)

# Clean+

App para macOS que reúne limpeza, atualização de apps e manutenção do Mac. Explica em português o que cada coisa faz e deixa a decisão com você.

## Recursos

- **Visão geral**: armazenamento, memória, processador, bateria e Lixo em uma tela
- **Atualizações**: encontra versões novas dos seus apps e instala por você
- **Desinstalar**: remove o app e os arquivos que ele deixaria para trás, e acha sobras de apps já removidos
- **Limpeza**: caches, logs, arquivos de desenvolvimento e instaladores esquecidos
- **Arquivos grandes**: mostra o que ocupa espaço, com uma recomendação para cada arquivo
- **Inicialização**: o que abre junto com o Mac, com destaque para itens quebrados
- **Manutenção**: memória, DNS, menu "Abrir com", snapshots do Time Machine e Spotlight

![Telas de Limpeza e de Manutenção](docs/telas.png)

## Você no controle

- **Vai para o Lixo primeiro.** Limpeza e desinstalação movem os arquivos para o Lixo, então dá para voltar atrás até esvaziá-lo.
- **Você revisa antes.** A análise só lê. Nada sai do lugar sem a sua confirmação.
- **Atualizações verificadas.** O Clean+ confere a assinatura do app baixado antes de trocar a versão instalada.

## Como instalar

Ainda não há um instalador pronto para baixar. Para compilar, você precisa do macOS 14 ou mais novo e do Xcode.

```bash
git clone https://github.com/galvaodeoliveirab/CleanPlus.git
cd CleanPlus
./build.sh --instalar
```

Para o Clean+ enxergar todas as pastas, ative-o em **Ajustes > Privacidade e Segurança > Acesso Total ao Disco**. Sem isso ele funciona, mas não vê alguns itens, como o cache do Safari e o tamanho do Lixo.

## Tecnologias

Swift · SwiftUI · AppKit · Swift Package Manager

<sub>As imagens usam dados de exemplo.</sub>
