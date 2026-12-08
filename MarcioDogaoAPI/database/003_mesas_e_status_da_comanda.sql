/*
  Acerta o banco MarcioDogaoAPP para o app do garçom (tabela Mesa e Comanda.Status).
  Pode rodar mais de uma vez: só muda o que ainda não estiver certo.

    sqlcmd -S localhost -E -C -f 65001 -i database\003_mesas_e_status_da_comanda.sql

  Ou abra no SSMS e aperte F5.

  O que faz:
    1. Mesa.Numero, Comanda.Mesa e Comanda.Numero_Comanda passam de CHAR(2) para VARCHAR(2).
       CHAR completa com espaço: a mesa "7" virava "7 " e a API deixava abrir duas comandas nela.
    2. Comanda.Status fica obrigatória, com padrão 'Aberta'. Comandas antigas sem status
       recebem 'Fechada' se todos os pedidos foram pagos, senão 'Aberta'.
    3. Mesa.Numero não pode se repetir.
    4. Confere (só avisa, não muda) se as tabelas têm chave primária com numeração automática.
*/
USE MarcioDogaoAPP;
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO

-- Antes de mudar o tipo, a coluna não pode estar presa a índice/regra (fora o UQ_Mesa_Numero, que é recriado).
IF EXISTS (
    SELECT 1
    FROM sys.index_columns ic
    JOIN sys.indexes i  ON i.object_id = ic.object_id AND i.index_id = ic.index_id
    JOIN sys.columns c  ON c.object_id = ic.object_id AND c.column_id = ic.column_id
    WHERE ((ic.object_id = OBJECT_ID('dbo.Comanda') AND c.name IN ('Mesa', 'Numero_Comanda'))
        OR (ic.object_id = OBJECT_ID('dbo.Mesa') AND c.name = 'Numero' AND i.is_primary_key = 1))
)
BEGIN
    RAISERROR('Comanda.Mesa, Comanda.Numero_Comanda ou Mesa.Numero faz parte de um índice ou chave. Mande o resultado deste script para o Claude ajustar.', 16, 1);
    SET NOEXEC ON;   -- não roda mais nada daqui para baixo
END
GO

BEGIN TRANSACTION;

-- 1. CHAR(2) -> VARCHAR(2), tirando o espaço que o CHAR colocou
DECLARE @sql NVARCHAR(MAX);

IF EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.Mesa') AND name = 'Numero' AND system_type_id = TYPE_ID('char'))
BEGIN
    -- índices/regras de "único" já existentes em Mesa.Numero (o nome pode ser qualquer um)
    DECLARE @idx SYSNAME, @ehRegra BIT;
    DECLARE indices CURSOR LOCAL FAST_FORWARD FOR
        SELECT i.name, i.is_unique_constraint
        FROM sys.indexes i
        JOIN sys.index_columns ic ON ic.object_id = i.object_id AND ic.index_id = i.index_id
        JOIN sys.columns c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
        WHERE i.object_id = OBJECT_ID('dbo.Mesa') AND c.name = 'Numero' AND i.is_primary_key = 0;
    OPEN indices;
    FETCH NEXT FROM indices INTO @idx, @ehRegra;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @sql = CASE WHEN @ehRegra = 1
            THEN N'ALTER TABLE dbo.Mesa DROP CONSTRAINT ' + QUOTENAME(@idx)
            ELSE N'DROP INDEX ' + QUOTENAME(@idx) + N' ON dbo.Mesa' END;
        EXEC (@sql);
        FETCH NEXT FROM indices INTO @idx, @ehRegra;
    END
    CLOSE indices; DEALLOCATE indices;

    ALTER TABLE dbo.Mesa ALTER COLUMN Numero VARCHAR(2) NOT NULL;
    PRINT 'Mesa.Numero agora é VARCHAR(2).';
END

IF EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.Comanda') AND name = 'Mesa' AND system_type_id = TYPE_ID('char'))
BEGIN
    ALTER TABLE dbo.Comanda ALTER COLUMN Mesa VARCHAR(2) NULL;
    PRINT 'Comanda.Mesa agora é VARCHAR(2).';
END

IF EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.Comanda') AND name = 'Numero_Comanda' AND system_type_id = TYPE_ID('char'))
BEGIN
    ALTER TABLE dbo.Comanda ALTER COLUMN Numero_Comanda VARCHAR(2) NULL;
    PRINT 'Comanda.Numero_Comanda agora é VARCHAR(2).';
END

UPDATE dbo.Mesa    SET Numero = RTRIM(LTRIM(Numero))                 WHERE DATALENGTH(Numero) <> DATALENGTH(RTRIM(LTRIM(Numero)));
UPDATE dbo.Comanda SET Mesa = RTRIM(LTRIM(Mesa))                     WHERE DATALENGTH(Mesa) <> DATALENGTH(RTRIM(LTRIM(Mesa)));
UPDATE dbo.Comanda SET Numero_Comanda = RTRIM(LTRIM(Numero_Comanda)) WHERE DATALENGTH(Numero_Comanda) <> DATALENGTH(RTRIM(LTRIM(Numero_Comanda)));

-- 3. Mesa.Numero único
IF NOT EXISTS (
    SELECT 1 FROM sys.indexes i
    JOIN sys.index_columns ic ON ic.object_id = i.object_id AND ic.index_id = i.index_id
    JOIN sys.columns c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
    WHERE i.object_id = OBJECT_ID('dbo.Mesa') AND c.name = 'Numero' AND i.is_unique = 1
)
BEGIN
    ALTER TABLE dbo.Mesa ADD CONSTRAINT UQ_Mesa_Numero UNIQUE (Numero);
    PRINT 'Mesa.Numero agora não se repete.';
END

-- 2. Comanda.Status obrigatória com padrão 'Aberta'
UPDATE c SET Status =
    CASE WHEN EXISTS (SELECT 1 FROM dbo.Pedido p WHERE p.CodComan = c.CodComan)
          AND NOT EXISTS (SELECT 1 FROM dbo.Pedido p WHERE p.CodComan = c.CodComan
                          AND NOT EXISTS (SELECT 1 FROM dbo.Pagamento pg WHERE pg.CodPed = p.CodPed))
         THEN 'Fechada' ELSE 'Aberta' END
FROM dbo.Comanda c
WHERE c.Status IS NULL OR c.Status NOT IN ('Aberta', 'Fechada');

IF EXISTS (SELECT 1 FROM sys.columns WHERE object_id = OBJECT_ID('dbo.Comanda') AND name = 'Status' AND is_nullable = 1)
BEGIN
    ALTER TABLE dbo.Comanda ALTER COLUMN Status VARCHAR(20) NOT NULL;
    PRINT 'Comanda.Status agora é obrigatória.';
END

IF NOT EXISTS (SELECT 1 FROM sys.default_constraints WHERE parent_object_id = OBJECT_ID('dbo.Comanda')
               AND parent_column_id = COLUMNPROPERTY(OBJECT_ID('dbo.Comanda'), 'Status', 'ColumnId'))
BEGIN
    ALTER TABLE dbo.Comanda ADD CONSTRAINT DF_Comanda_Status DEFAULT 'Aberta' FOR Status;
    PRINT 'Comanda.Status agora começa como ''Aberta''.';
END

IF NOT EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = 'CK_Comanda_Status')
BEGIN
    ALTER TABLE dbo.Comanda ADD CONSTRAINT CK_Comanda_Status CHECK (Status IN ('Aberta', 'Fechada'));
    PRINT 'Comanda.Status só aceita Aberta ou Fechada.';
END

COMMIT TRANSACTION;
GO

-- 4. Conferência: cada tabela precisa de chave primária com numeração automática (IDENTITY)
SELECT t.name AS Tabela,
       c.name AS Codigo,
       CASE WHEN c.is_identity = 1 THEN 'ok' ELSE 'FALTA numeração automática' END AS AutoNumero,
       CASE WHEN pk.object_id IS NOT NULL THEN 'ok' ELSE 'FALTA chave primária' END AS ChavePrimaria
FROM (VALUES ('Caixa','CodCaix'), ('Cardapio','CodCar'), ('Comanda','CodComan'), ('DashBoard','CodDash'),
             ('Login','CodLog'), ('Mesa','CodMesa'), ('Movimentacao_Caixa','CodMov'), ('Pagamento','CodPag'),
             ('Pedido','CodPed'), ('Pedido_Feito','CodPed_Fei'), ('Preco','CodPer')) AS esperado(tabela, coluna)
JOIN sys.tables t  ON t.name = esperado.tabela
JOIN sys.columns c ON c.object_id = t.object_id AND c.name = esperado.coluna
LEFT JOIN (SELECT ic.object_id, ic.column_id
           FROM sys.indexes i JOIN sys.index_columns ic ON ic.object_id = i.object_id AND ic.index_id = i.index_id
           WHERE i.is_primary_key = 1) pk ON pk.object_id = c.object_id AND pk.column_id = c.column_id
ORDER BY t.name;

SET NOEXEC OFF;
PRINT 'Script 003 terminado.';
GO
