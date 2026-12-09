### Organização do código no projeto:
- O projeto é a oslib, e está em D:\programs\mt5\desen\MQL5\Include\oslib
- Há links simbólicos de pastas da oslib para dentro de pastas específicas do metatrader5 da modal e de desenvolvimento.
  - Foque apenas no de desenvolvimento.
  - O script que faz isso está em D:\programs\mt5\desen\MQL5\Include\oslib\osres\define_ambiente.bat

### Organização pastas dentro de oslib
- oslib/osc/ : classes
  - cp/ : Paineis de controle usados em alguns EAs
  - data/ : manipulacao de dados
  - est/ : estatisticas
  - exp/ : classes de expert advisors e estratégias
  - trade/ : auxiliares de trade, posicoes, etc
  - Classes abaixo de osc e fora das pastas particulares ainda devem ser classificadas ou descartadas
- oslib/ose/ : experts advisors
- oslib/osi/ : indicadores
- oslib/osp/ : programs de teste em python (nao considere em analises a menos que eu solicite)
- oslib/osres/ : programa de instalação do projeto ( único que vale é o define_ambiente.bat)
- oslib/scr/ : scripts de teste (nao considere em analises a menos que eu solicite)
- oslib/svc/ : serviços
- oslib/tst/ : testes (nao considere em analises a menos que eu solicite)
- Abaixo de oslib/ e fora de pastas internas há classes que serão apagadas na próxima oportunidade. Só considere se estiverem sendo importadas por algum programa sob análise.

### documentação
- Deve haver um arquivo .md com a documentação do programa mql5 correspondente;
  - Ao alterar/criar EAs, Indicadores, Scripts e Serviços mql5, verifique se é necessário alterar/criar o arquivo .md correspondente;
  - Faça o mesmo para classes e demais arquivos include (.mqh).

### Convenções de código
- Procure manter o código fonte modularizado. Use funções e classes para melhorar a legibilidade e manutenção do código.
  - Evite duplicação de código a todo custo
  - Use funções para deixar clara a intenção, mesmo que não haja duplicidade de código;
  - Evite nomes genéricos para funções. Use nomes explicativos. Ex: evite processarDados(); melhor calcularMelhoresBidAsk();
- Mantenha o código organizado e legível.
- Prefira nomes descritivos; métodos e funções começam com letra minúscula.
- Evite variáveis booleanas usadas como flags quando houver uma alternativa clara.
- Use chaves na mesma linha da condição ou declaração:
  ```mql5
  if(condicao){
     acao();
  }

### performance
- Os programas devem primar pela velocidade de execução. Os algorítimos devem ser eficientes e otimizados para minimizar o uso de recursos computacionais.

### Como trabalhar
1. Inspecione o código e procure implementações existentes antes de criar novas classes ou funções.
2. Reutilize código existente quando adequado; se ele tiver problemas, compare o custo de corrigi-lo com o de criar uma solução nova.
3. Faça alterações pequenas e coerentes com a estrutura e o estilo já adotados.
4. Considere o impacto em todos os programas que usam classes ou includes alterados.
5. Ao alterar um programa ou include MQL5, verifique se a documentação `.md` correspondente também precisa ser atualizada ou criada.
6. Se uma classe da oslib já tiver uma implementação em mql5, avalie se é melhor usar a implementação mql5.
  
### compilação
- sempre compilar mql 5 com a opção /portable;
- Após compilar programas mql5, não delete o arquivo .ex5 gerado. Delete o log gerado;

### análises
1. Pedágio é uma tarifa por contrato, que uso para minimizar a vantagem que os EAs tem nas filas dos books de contas demo.
2. Quando eu solicitar análise e vc perceber que precisa saber as tarifas manuais e pedágio das transações, aplique assim:
   1. WIN
      1. Pedágio fixo 0.6 por contrato
      2. Tarifa. Depende da quantidade de contratos WIN negociados no dia.
         1. Até 25 contratos 0.5
         2. Até 250 contratos 0.47
         3. Até 750 contratos 0.33
         4. Até 2500 contratos 0.21
         5. Até 7500 contratos 0.19
         6. Até 17500 contratos 0.14
         7. Mais de 17500 contratos 0.13
   2. WDO
      1. Pedágio fixo de 3.0 por contrato
      2. Tarifa. Depende da quantidade de contratos WDO negociados no dia.
         1. Até 80 contratos: 2.5
         2. Até 2000 contratos 2.0
         3. Até 4000 contratos 1.6
         4. Até 6000 contratos 1.5
         5. Até 10000 contratos 1.4
         6. Até 12000 contratos 1.3
         7. Até 24000 contratos 1.2
         8. Mais de 24000 contratos 1.0
   3. demais ativos, zero
3. Bancos de dados, onde ficam gravadas as sessoes de operação do ose-p8-002-000-mm.mq5
   - C:\Users\marco\AppData\Roaming\MetaQuotes\Terminal\Common\Files\ose_mm_<nr_da_conta>_*.sqlite
4. Relatórios do metatrader 5 com os detalhes da operação do dia;
   - D:\programs\mt5\desen\MQL5\Profiles\Templates\ReportHistory-<nr_da_conta>-*.xlsx
5. Busque os paâmetros de operação dos EAs em D:\programs\mt5\desen\MQL5\Profiles\Templates\*.set

### Referências MQL5
1. D:\repogit\oslib\doc\mql5_portuguese.pdf
2. D:\repogit\oslib\doc\mql5book.pdf
3. D:\repogit\oslib\doc\neuronetworksbook.pdf
