-- publicar: auto
-- Revisão geral com o Fable (25/12/2026), lote 3: robôs do banco desencontrados.
-- Nos minutos :00, :15, :30 e :45 saíam juntos, no mesmo segundo, até 12 robôs que chamam funções do servidor. Cerca de 2,5% dessas
-- chamadas morriam em timeout de DNS (o pedido nem saía do banco): o aviso de fim de passeio e o de atendimento inativo perdiam a
-- rodada (15 min de atraso) e os robôs de 1 em 1 minuto (aprovação do dono, aviso de aprovação, resgate, publicar site) atrasavam.
-- Só o horário muda; o comando de cada robô fica igual. Idempotente.
do $$
declare r record;
begin
  for r in
    select j.jobid, v.novo from cron.job j
      join (values
        ('fim-dos-passeios',        '2-59/15 * * * *'),
        ('chat-inativo',            '4-59/15 * * * *'),
        ('aviso-seguranca',         '6-59/15 * * * *'),
        ('aviso-cadastro-vendedor', '8-59/15 * * * *'),
        ('aviso-navio',             '11-59/15 * * * *'),
        ('asaas-docs-rejeitados',   '5-59/10 * * * *'),
        ('clima-alertas',           '13-59/20 * * * *')
      ) as v(nome, novo) on v.nome = j.jobname
     where j.schedule is distinct from v.novo
  loop
    perform cron.alter_job(r.jobid, schedule := r.novo);
  end loop;
end $$;
