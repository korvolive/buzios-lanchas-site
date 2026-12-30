-- publicar: auto
-- Lista de passageiros (Rodrigo 30/12/2026): "preciso que eles preencham pelo menos um dia antes".
-- A edge "passageiros" insiste na véspera (16h e 19h30) e avisa o Rodrigo às 20h da véspera se a lista da Miss Bardot ainda faltar.
alter table public.listas_passageiros add column if not exists insistencias int not null default 0;
alter table public.listas_passageiros add column if not exists insistida_em timestamptz;
alter table public.listas_passageiros add column if not exists falta_vespera_em timestamptz;
-- libera a criação do modelo novo (passageiros_vespera) na próxima rodada, sem esperar as 6 h
update public.passageiros_config set modelo_em = null where id = 1;
-- o cliente de 31/12 que recebeu o link à mão às 16:15 de 30/12 conta como já insistido uma vez (não recebe outro logo em seguida)
update public.listas_passageiros set insistida_em = '2026-12-30 19:15:00+00', insistencias = greatest(insistencias, 1) where id = 4 and preenchida_em is null;
