-- publicar: auto
-- Rodrigo (regra salva): pré-reserva vencida da Miss Bardot nunca ganha novo prazo curto. O aviso automático do WhatsApp
-- já foi corrigido na VPS em 11/12; aqui o texto que vencer_pre_pedidos grava no chat do app (suporte) também deixa de
-- oferecer prazo curto quando a lancha é a Miss Bardot: só diz que o prazo terminou e pergunta se a pessoa quer um link novo.
-- Outras lanchas seguem iguais. create or replace (sem drop): as permissões da função ficam como estão.
-- Idempotente: só troca se a função ainda não tiver o texto da Miss Bardot.
do $do$
declare def text;
begin
  def := pg_get_functiondef('public.vencer_pre_pedidos'::regproc);
  if position('mandamos um link novo' in def) = 0
     and position('values (cid, null, ''O prazo para pagar o sinal terminou' in def) > 0
     and position(''', para o pagamento. É só responder aqui.'', ''venceu:0''' in def) > 0 then
    def := replace(def, 'values (cid, null, ''O prazo para pagar o sinal terminou',
      'values (cid, null, case when r.lancha = ''miss-bardot'' then ''O prazo para pagar o sinal terminou, e a lancha voltou a ficar disponível para outras pessoas. Você ainda tem interesse? Se quiser, mandamos um link novo. É só responder aqui.'' else ''O prazo para pagar o sinal terminou');
    def := replace(def, ''', para o pagamento. É só responder aqui.'', ''venceu:0''',
      ''', para o pagamento. É só responder aqui.'' end, ''venceu:0''');
    execute def;
  end if;
end $do$;
